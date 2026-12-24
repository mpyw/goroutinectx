package flow

import (
	"fmt"
	"go/constant"
	"go/token"
	"go/types"
	"slices"
	"strings"
	"testing"

	"golang.org/x/tools/go/ssa"
)

// resolvedExhaustedWalk is a walk that has done all the work it may.
func resolvedExhaustedWalk() resolvedWalk {
	w := resolvedWalk{f: NewFlow()}
	w.f.steps = resolvedMaxSteps + 1
	return w
}

// TestResolvedWalkStopsWhenExhausted checks that every step of a resolution
// gives up, leaving the value not followed, once the walk has done all the
// work it may.
func TestResolvedWalkStopsWhenExhausted(t *testing.T) {
	t.Parallel()

	key := ssa.NewConst(constant.MakeString("a"), types.Typ[types.String])

	if _, ok := resolvedValues(key, resolvedExhaustedWalk()); ok {
		t.Error("resolvedValues followed a value past the bound")
	}
	if _, ok := resolvedPartStores(key, nil, nil, resolvedExhaustedWalk()); ok {
		t.Error("resolvedPartStores followed a part past the bound")
	}
	if _, ok := resolvedPart(key, []int{0}, resolvedExhaustedWalk()); ok {
		t.Error("resolvedPart followed a part past the bound")
	}
	if _, ok := resolvedLookups(&ssa.Lookup{Index: key}, resolvedExhaustedWalk()); ok {
		t.Error("resolvedLookups followed a lookup past the bound")
	}
	if _, ok := resolvedSliceElemsAt(key, resolvedExhaustedWalk()); ok {
		t.Error("resolvedSliceElemsAt followed a slice past the bound")
	}
}

// TestResolvedMayBeUnsetValues checks the values resolvedMayBeUnset gives no
// load of a variable: it follows a Phi once for each value and a type
// change, stops at any other value, and cannot tell past the bound.
func TestResolvedMayBeUnsetValues(t *testing.T) {
	t.Parallel()

	key := ssa.NewConst(constant.MakeString("a"), types.Typ[types.String])
	for _, v := range []ssa.Value{
		key,
		&ssa.Phi{Edges: []ssa.Value{key, key}},
		&ssa.ChangeType{X: key},
		&ssa.UnOp{Op: token.ARROW, X: key},
	} {
		if resolvedMayBeUnset(NewFlow(), v) {
			t.Errorf("resolvedMayBeUnset(%T) = true, want false", v)
		}
	}
	if !resolvedMayBeUnset(resolvedExhaustedWalk().f, key) {
		t.Error("resolvedMayBeUnset told a value past the bound")
	}
	if resolvedUnsetAt(&ssa.FieldAddr{}, nil) {
		t.Error("resolvedUnsetAt took a part of a variable as unset")
	}
}

// TestResolvedAppendNew checks that a value already held is not added again.
func TestResolvedAppendNew(t *testing.T) {
	t.Parallel()

	a := ssa.NewConst(constant.MakeInt64(1), types.Typ[types.Int])
	b := ssa.NewConst(constant.MakeInt64(2), types.Typ[types.Int])
	got := resolvedAppendNew([]ssa.Value{a}, a, b, b)
	if len(got) != 2 || got[0] != a || got[1] != b {
		t.Errorf("resolvedAppendNew = %v, want [a b]", got)
	}
}

// resolvedScanSrc has a variable x of h that the closure h returns reads,
// and a function g outside h.
const resolvedScanSrc = `package p

func h() func() int {
	x := 1
	return func() int { return x }
}

func g() int { return 2 }
`

// TestResolvedScanFromClosureCannotTell checks that the stores a closure
// sees are not scanned for when the load is not in a closure of the
// variable's function, or the closure is made more than once.
func TestResolvedScanFromClosureCannotTell(t *testing.T) {
	t.Parallel()

	pkg := buildClosurePackage(t, resolvedScanSrc)
	h := pkg.Func("h")
	var x *ssa.Alloc
	var made *ssa.MakeClosure
	for _, instr := range h.Blocks[0].Instrs {
		switch v := instr.(type) {
		case *ssa.Alloc:
			x = v
		case *ssa.MakeClosure:
			made = v
		}
	}
	if x == nil || made == nil {
		t.Fatal("no variable or closure in h")
	}
	visit := func(ssa.Instruction) bool { return false }

	outside := pkg.Func("g").Blocks[0].Instrs[0]
	if resolvedScanFromClosure(outside, x, visit) {
		t.Error("resolvedScanFromClosure scanned for a load outside the variable's function")
	}

	// A function literal is made once. Make it twice, to see that a closure
	// made more than once is not scanned for.
	block := made.Block()
	block.Instrs = append(block.Instrs[:len(block.Instrs)-1], made, block.Instrs[len(block.Instrs)-1])
	inside := h.AnonFuncs[0].Blocks[0].Instrs[0]
	if resolvedScanFromClosure(inside, x, visit) {
		t.Error("resolvedScanFromClosure scanned for a closure made twice")
	}
}

// resolvedWritesSrc writes the field a of a variable s twice, with a write
// of another field between.
const resolvedWritesSrc = `package p

type T struct{ a, b int }

func k() T {
	var s T
	s.a = 1
	s.b = 2
	s.a = 3
	return s
}
`

// TestResolvedPartStoresInOrder checks that the stores of a part, when no
// load says which of them it can read, are given in the order they are
// found, on every call (#294).
func TestResolvedPartStoresInOrder(t *testing.T) {
	t.Parallel()

	pkg := buildClosurePackage(t, resolvedWritesSrc)
	var fieldA *ssa.FieldAddr
	for _, instr := range pkg.Func("k").Blocks[0].Instrs {
		if fa, ok := instr.(*ssa.FieldAddr); ok && fa.Field == 0 {
			fieldA = fa
			break
		}
	}
	if fieldA == nil {
		t.Fatal("no address of s.a in k")
	}

	// Nothing tells when init runs in k.
	at := pkg.Func("init").Blocks[0].Instrs[0]
	for range 5 {
		values, ok := resolvedPartStores(fieldA, nil, at, resolvedWalk{f: NewFlow()})
		var got []string
		for _, v := range values {
			got = append(got, v.String())
		}
		if !ok || !slices.Equal(got, []string{"1:int", "3:int"}) {
			t.Errorf("resolvedPartStores(&s.a) = %v, %v, want [1:int 3:int], true", got, ok)
		}
	}
}

// TestResolvedStoresAtUnknownPlace checks that every store of a variable
// counts when nothing tells which of them a load can read.
func TestResolvedStoresAtUnknownPlace(t *testing.T) {
	t.Parallel()

	pkg := buildClosurePackage(t, `package p

func k() func() int {
	x := 1
	x = 2
	return func() int { return x }
}
`)
	x := pkg.Func("k").AnonFuncs[0].FreeVars[0]
	// Nothing tells when init runs in k.
	at := pkg.Func("init").Blocks[0].Instrs[0]
	values, ok := resolvedStoresAt(x, at, resolvedWalk{f: NewFlow()})
	if !ok || len(values) != 2 {
		t.Errorf("resolvedStoresAt(x) = %v, %v, want both stores, true", values, ok)
	}
}

// resolvedPartSrc sets a part of a struct, after the whole of it.
const resolvedPartSrc = `package p

type inner struct{ f func() }

type holder struct{ in inner }

func sinkInner(inner) {}

func h(given inner) {
	var a holder
	a.in = given
	a.in.f = func() {}
	sinkInner(a.in)
}
`

// TestResolvedPartWrittenLater checks that a struct is not taken as the value
// stored last to the whole of it when a part of it was set since.
func TestResolvedPartWrittenLater(t *testing.T) {
	t.Parallel()

	v := judgeSinkArg(t, buildClosurePackage(t, resolvedPartSrc).Func("h"))
	if sources, complete := NewFlow().Sources(v); complete {
		t.Errorf("Sources = %v and nothing else, though a part of it was set later", sources)
	}
}

// TestResolvedFanOutIsLinear checks that a struct field copied from another
// variable on each of many branches, a few levels deep, is resolved in work
// linear in the code, not exponential (#169). Each store is resolved once, and
// each value is kept once.
func TestResolvedFanOutIsLinear(t *testing.T) {
	t.Parallel()

	const levels, branches = 6, 31
	var src strings.Builder
	src.WriteString("package p\n\ntype holder struct{ fn func() }\n\nfunc sink(func()) {}\n\n")
	src.WriteString("func h(n int) {\n\tvar v0 holder\n\tv0.fn = func() {}\n\t_ = v0.fn\n")
	for i := 1; i <= levels; i++ {
		fmt.Fprintf(&src, "\tvar v%d holder\n\tswitch n {\n", i)
		for c := range branches {
			fmt.Fprintf(&src, "\tcase %d:\n\t\tv%d = v%d\n", c, i, i-1)
		}
		fmt.Fprintf(&src, "\t}\n\t_ = v%d.fn\n", i)
	}
	fmt.Fprintf(&src, "\tsink(v%d.fn)\n}\n", levels)

	f := NewFlow()
	sources, complete := f.Sources(judgeSinkArg(t, buildClosurePackage(t, src.String()).Func("h")))
	if !complete || len(sources) != 1 || sources[0].Kind != SourceLiteral {
		t.Errorf("Sources = %v, %v, want the one literal", sources, complete)
	}
	if limit := 5 * levels * branches; f.steps > limit {
		t.Errorf("the question took %d steps, want at most %d", f.steps, limit)
	}
}
