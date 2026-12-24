//declscope:namespace waiter

package flow

import (
	"testing"

	"golang.org/x/tools/go/ssa"
	"pgregory.net/rapid"
)

// waiterSitesOutsideLoops gives the calls of site that run at most once, up
// to eight.
func waiterSitesOutsideLoops(fn *ssa.Function) []ssa.Instruction {
	var sites []ssa.Instruction
	for _, call := range cfggenCalls(fn, "site") {
		if !waiterInLoop(call.Block()) && len(sites) < 8 {
			sites = append(sites, call)
		}
	}
	return sites
}

// waiterRunSends runs fn forward, over every state it can be in, and gives
// the most sends of the sites one run reaches, and whether some run reaches
// two of them. A state is a block and the set of sites reached before it.
func waiterRunSends(fn *ssa.Function, sites []ssa.Instruction, sends map[ssa.Instruction]int) (most int, together map[[2]ssa.Instruction]bool) {
	type state struct {
		b       *ssa.BasicBlock
		reached int
	}
	together = make(map[[2]ssa.Instruction]bool)
	seen := make(map[state]bool)
	todo := []state{{b: fn.Blocks[0]}}
	for len(todo) > 0 {
		s := todo[len(todo)-1]
		todo = todo[:len(todo)-1]
		if seen[s] {
			continue
		}
		seen[s] = true
		reached := s.reached
		for _, instr := range s.b.Instrs {
			for i, site := range sites {
				if instr == site {
					reached |= 1 << i
				}
			}
		}
		sum := 0
		for i, a := range sites {
			if reached>>i&1 == 0 {
				continue
			}
			sum += sends[a]
			for j, b := range sites {
				if reached>>j&1 == 1 {
					together[[2]ssa.Instruction{a, b}] = true
				}
			}
		}
		most = max(most, sum)
		for _, succ := range s.b.Succs {
			todo = append(todo, state{succ, reached})
		}
	}
	return most, together
}

// TestWaiterMostSendsMatchesRuns checks that the sends counted for sites in
// one function are the most any run of it makes, neither fewer, as a send
// could then block, nor more, as a waiter would then be reported (#350). Two
// sites exclude each other exactly when no run reaches both (#355).
func TestWaiterMostSendsMatchesRuns(t *testing.T) {
	t.Parallel()

	rapid.Check(t, func(t *rapid.T) {
		fn, src := cfggenFunc(t)
		sites := waiterSitesOutsideLoops(fn)
		sends := make(map[ssa.Instruction]int)
		for _, site := range sites {
			sends[site] = rapid.IntRange(0, 3).Draw(t, "sends")
		}
		most, together := waiterRunSends(fn, sites, sends)
		if got := waiterMostSends(sends); got != most {
			t.Fatalf("waiterMostSends = %d, want %d\n%s", got, most, src)
		}
		for i, a := range sites {
			for _, b := range sites[i+1:] {
				got := waiterExclusive([]ssa.Instruction{a, b}, make(map[*ssa.MakeClosure]bool))
				if want := !together[[2]ssa.Instruction{a, b}]; got != want {
					t.Fatalf("waiterExclusive of the sites in blocks %d and %d = %v, want %v\n%s", a.Block().Index, b.Block().Index, got, want, src)
				}
			}
		}
	})
}

// TestWaiterMostSendsInputs checks that the generated functions have sites
// that exclude each other, and sites that do not.
func TestWaiterMostSendsInputs(t *testing.T) {
	t.Parallel()

	floors := map[string]int{"exclusive": 160, "together": 240}
	cfggenFloors(t, 200, floors, func(fn *ssa.Function, add func(string)) {
		sites := waiterSitesOutsideLoops(fn)
		_, together := waiterRunSends(fn, sites, nil)
		for i, a := range sites {
			for _, b := range sites[i+1:] {
				if together[[2]ssa.Instruction{a, b}] {
					add("together")
				} else {
					add("exclusive")
				}
			}
		}
	})
}
