//declscope:namespace resolve

package flow

import (
	"maps"
	"slices"
	"testing"

	"golang.org/x/tools/go/ssa"
	"pgregory.net/rapid"
)

// resolvedLoadOf gives the load a call of use reads, and the variable.
func resolvedLoadOf(use *ssa.Call) (*ssa.UnOp, *ssa.Alloc) {
	load := use.Call.Args[0].(*ssa.UnOp)
	return load, load.X.(*ssa.Alloc)
}

// resolvedReads runs fn forward, over every state it can be in, and gives
// what the load may read from a: the values stored to it, nil among them when
// no store has set it since it was made. A state is a block and what a holds
// at its start, so the search ends though paths through a loop do not.
func resolvedReads(fn *ssa.Function, a *ssa.Alloc, load *ssa.UnOp) map[ssa.Value]bool {
	type state struct {
		b    *ssa.BasicBlock
		held ssa.Value
	}
	read := make(map[ssa.Value]bool)
	seen := make(map[state]bool)
	todo := []state{{b: fn.Blocks[0]}}
	for len(todo) > 0 {
		s := todo[len(todo)-1]
		todo = todo[:len(todo)-1]
		if seen[s] {
			continue
		}
		seen[s] = true
		held := s.held
		for _, instr := range s.b.Instrs {
			switch x := instr.(type) {
			case *ssa.Alloc:
				if x == a {
					held = nil
				}
			case *ssa.Store:
				if x.Addr == a {
					held = x.Val
				}
			case *ssa.UnOp:
				if x == load {
					read[held] = true
				}
			}
		}
		for _, succ := range s.b.Succs {
			todo = append(todo, state{succ, held})
		}
	}
	return read
}

// TestResolvedReachingStoresMatchRuns checks that the stores found by going
// back from a load are those a run of the function can leave there, on every
// path, loops included, and that a variable may be unset exactly when some
// run reads it so (#146, #147, #364).
func TestResolvedReachingStoresMatchRuns(t *testing.T) {
	t.Parallel()

	rapid.Check(t, func(t *rapid.T) {
		fn, src := cfggenFunc(t)
		for _, use := range cfggenCalls(fn, "use") {
			load, a := resolvedLoadOf(use)
			want := resolvedReads(fn, a, load)
			got := make(map[ssa.Value]bool)
			for _, v := range resolvedReachingStores(a, load) {
				got[v] = true
			}
			if resolvedUnsetAt(a, load) {
				got[nil] = true
			}
			if !maps.Equal(got, want) {
				t.Fatalf("a load of %s in block %d reads %v, want %v\n%s", a.Comment, load.Block().Index, got, want, src)
			}
		}
	})
}

// TestResolvedReachingStoresInputs checks that the generated functions have
// the loads the property is about.
func TestResolvedReachingStoresInputs(t *testing.T) {
	t.Parallel()

	floors := map[string]int{"load": 650, "several values": 70, "unset or set": 28, "variable of a loop": 90}
	cfggenFloors(t, 200, floors, func(fn *ssa.Function, add func(string)) {
		for _, use := range cfggenCalls(fn, "use") {
			load, a := resolvedLoadOf(use)
			reads := resolvedReads(fn, a, load)
			add("load")
			if len(reads) > 1 {
				add("several values")
				if reads[nil] {
					add("unset or set")
				}
			}
			if waiterInLoop(a.Block()) {
				add("variable of a loop")
			}
		}
	})
}

// TestResolvedPathCoversLeaves checks resolvedPathCovers on every two paths
// into a value of three levels with two parts each: a write covers a read
// when it sets every leaf read, and is partial when it sets only some.
func TestResolvedPathCoversLeaves(t *testing.T) {
	t.Parallel()

	const levels = 3
	paths := [][]int{{}}
	for i := 0; i < len(paths); i++ {
		if len(paths[i]) < levels {
			paths = append(paths, append(slices.Clone(paths[i]), 0), append(slices.Clone(paths[i]), 1))
		}
	}
	// Each leaf is a bit of the set.
	leaves := func(path []int) (set int) {
		for leaf := range 1 << levels {
			under := true
			for i, part := range path {
				under = under && leaf>>i&1 == part
			}
			if under {
				set |= 1 << leaf
			}
		}
		return set
	}
	for _, write := range paths {
		for _, read := range paths {
			written := leaves(write) & leaves(read)
			covers, partial := resolvedPathCovers(write, read)
			if want := written == leaves(read); covers != want {
				t.Errorf("a write to %v covers a read of %v: %v, want %v", write, read, covers, want)
			}
			if want := written != 0 && written != leaves(read); partial != want {
				t.Errorf("a write to %v is a part of a read of %v: %v, want %v", write, read, partial, want)
			}
		}
	}
}
