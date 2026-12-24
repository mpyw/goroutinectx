package flow

import (
	"fmt"
	"go/ast"
	"go/parser"
	"go/token"
	"go/types"
	"strings"
	"testing"

	"golang.org/x/tools/go/ssa"
	"golang.org/x/tools/go/ssa/ssautil"
	"pgregory.net/rapid"
)

// cfggenFunc draws a function f of int variables with branches and loops,
// and builds it with every variable kept in memory, so that each read is a
// load and each write a store. A call of use reads a variable, and a call of
// site marks a place. The returned text is the source, for a failure.
//
//declscope:shared // resolve_property_test.go and waiter_property_test.go walk its blocks
func cfggenFunc(t *rapid.T) (*ssa.Function, string) {
	g := &cfggen{t: t}
	g.block(3, false, nil)
	src := "package p\n\nfunc c() bool { return false }\n\nfunc use(int) {}\n\nfunc site() {}\n\nfunc f() {\n" + g.b.String() + "}\n"

	fset := token.NewFileSet()
	file, err := parser.ParseFile(fset, "p.go", src, 0)
	if err != nil {
		t.Fatalf("%v\n%s", err, src)
	}
	pkg, _, err := ssautil.BuildPackage(&types.Config{}, fset, types.NewPackage("p", "p"), []*ast.File{file}, ssa.NaiveForm|ssa.SanityCheckFunctions)
	if err != nil {
		t.Fatalf("%v\n%s", err, src)
	}
	return pkg.Func("f"), src
}

// cfggenCalls gives the calls fn makes of the function called name.
//
//declscope:shared // resolve_property_test.go and waiter_property_test.go find the reads and the sites
func cfggenCalls(fn *ssa.Function, name string) []*ssa.Call {
	var calls []*ssa.Call
	for _, b := range fn.Blocks {
		for _, instr := range b.Instrs {
			if call, ok := instr.(*ssa.Call); ok && call.Call.StaticCallee() != nil && call.Call.StaticCallee().Name() == name {
				calls = append(calls, call)
			}
		}
	}
	return calls
}

// cfggenFloors draws n functions from fixed seeds, adds up what count gives
// for each, and requires each sum to reach its floor, so that a property does
// not pass for having nothing to check.
//
//declscope:shared // resolve_property_test.go and waiter_property_test.go check that their inputs are not empty
func cfggenFloors(t *testing.T, n int, floors map[string]int, count func(fn *ssa.Function, add func(kind string))) {
	t.Helper()
	got := make(map[string]int)
	gen := rapid.Custom(func(t *rapid.T) *ssa.Function {
		fn, _ := cfggenFunc(t)
		return fn
	})
	for seed := range n {
		count(gen.Example(seed), func(kind string) { got[kind]++ })
	}
	for kind, floor := range floors {
		if got[kind] < floor {
			t.Errorf("%d generated functions have %d of %q, want at least %d", n, got[kind], kind, floor)
		}
	}
	t.Logf("%d generated functions have %v", n, got)
}

// cfggen writes the body of one function.
type cfggen struct {
	t     *rapid.T
	b     strings.Builder
	names int
	value int
}

// block writes a few statements. vars are the variables in scope. A variable
// it declares is gone at its end, as in a loop, where each iteration makes a
// new one.
func (g *cfggen) block(depth int, inLoop bool, vars []string) {
	indent := strings.Repeat("\t", 4-depth)
	line := func(format string, args ...any) {
		g.b.WriteString(indent)
		fmt.Fprintf(&g.b, format, args...)
		g.b.WriteByte('\n')
	}
	for range rapid.IntRange(1, 5).Draw(g.t, "statements") {
		kind := rapid.IntRange(0, 9).Draw(g.t, "kind")
		if len(vars) == 0 && kind <= 3 {
			kind = 4
		}
		if depth == 0 && kind >= 6 && kind <= 8 {
			kind = 5
		}
		switch kind {
		case 0, 1:
			g.value++
			line("%s = %d", rapid.SampledFrom(vars).Draw(g.t, "var"), g.value)
		case 2, 3:
			line("use(%s)", rapid.SampledFrom(vars).Draw(g.t, "var"))
		case 4:
			name := fmt.Sprintf("x%d", g.names)
			g.names++
			line("var %s int", name)
			line("use(%s)", name)
			vars = append(vars[:len(vars):len(vars)], name)
		case 5:
			line("site()")
		case 6, 7:
			line("if c() {")
			g.block(depth-1, inLoop, vars)
			line("} else {")
			g.block(depth-1, inLoop, vars)
			line("}")
		case 8:
			line("for c() {")
			g.block(depth-1, true, vars)
			line("}")
		case 9:
			// Leaves the function, or the loop, early on some path.
			leave := "return"
			if inLoop {
				leave = rapid.SampledFrom([]string{"break", "continue", "return"}).Draw(g.t, "leave")
			}
			line("if c() {")
			line("\t%s", leave)
			line("}")
		}
	}
}
