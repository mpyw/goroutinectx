//declscope:namespace closure

package flow

import (
	"fmt"
	"strings"
	"testing"

	"golang.org/x/tools/go/ssa"
	"pgregory.net/rapid"

	"github.com/mpyw/goroutinectx/internal/ctxkind"
	"github.com/mpyw/goroutinectx/internal/deriver"
	"github.com/mpyw/goroutinectx/internal/funcspec"
)

// closureGraph is a graph of closures: closure i calls the variables of the
// closures in calls[i], and captures ctx when captures[i] is true.
type closureGraph struct {
	calls    [][]int
	captures []bool
}

// closureDrawGraph draws a graph of up to six closures, cycles included. Few
// of them capture ctx, so that most verdicts need the whole graph.
func closureDrawGraph(t *rapid.T) closureGraph {
	n := rapid.IntRange(1, 6).Draw(t, "closures")
	g := closureGraph{calls: make([][]int, n), captures: make([]bool, n)}
	for i := range n {
		g.calls[i] = rapid.SliceOfNDistinct(rapid.IntRange(0, n-1), 0, min(n, 3), rapid.ID).Draw(t, "calls")
		g.captures[i] = rapid.IntRange(0, 5).Draw(t, "captures") == 5
	}
	return g
}

// source writes g as a function h, whose closures are in the order of g.
func (g closureGraph) source() string {
	var b strings.Builder
	b.WriteString("package p\n\nimport \"context\"\n\nfunc h(ctx context.Context) {\n")
	for i := range g.calls {
		fmt.Fprintf(&b, "\tvar f%d func()\n", i)
	}
	for i, calls := range g.calls {
		fmt.Fprintf(&b, "\tf%d = func() {\n", i)
		if g.captures[i] {
			b.WriteString("\t\t_ = ctx.Err()\n")
		}
		for _, j := range calls {
			fmt.Fprintf(&b, "\t\tf%d()\n", j)
		}
		b.WriteString("\t}\n")
	}
	for i := range g.calls {
		fmt.Fprintf(&b, "\tgo f%d()\n", i)
	}
	b.WriteString("}\n")
	return b.String()
}

// reaches reports whether closure i captures ctx or runs, at any depth, one
// that does.
func (g closureGraph) reaches(i int) bool {
	seen := make([]bool, len(g.calls))
	todo := []int{i}
	for len(todo) > 0 {
		at := todo[len(todo)-1]
		todo = todo[:len(todo)-1]
		if seen[at] {
			continue
		}
		seen[at] = true
		if g.captures[at] {
			return true
		}
		todo = append(todo, g.calls[at]...)
	}
	return false
}

// TestClosureCapturesContextOnGraphs checks that a closure captures a context
// exactly when a closure it reaches captures one, on any graph and whatever
// was asked before (#239), a question that the bound cut short included.
func TestClosureCapturesContextOnGraphs(t *testing.T) {
	t.Parallel()

	imports := newFlowImporter()
	rapid.Check(t, func(t *rapid.T) {
		g := closureDrawGraph(t)
		pkg := imports.build(t, g.source())
		kinds := ctxkind.New(pkg.Prog, nil, "", pkg.Pkg)
		anon := pkg.Func("h").AnonFuncs
		p := &flowLiteralPolicy{flow: NewFlow(), kinds: kinds}
		judge := func(fn *ssa.Function) bool { return p.flow.ClosureCapturesContext(fn, kinds, p) }

		var asked []string
		for range rapid.IntRange(1, 8).Draw(t, "questions") {
			i := rapid.IntRange(0, len(anon)-1).Draw(t, "closure")
			if rapid.Bool().Draw(t, "cut") {
				left := rapid.IntRange(0, 30).Draw(t, "steps left")
				flowAskWithStepsLeft(p.flow, left, func() { judge(anon[i]) })
				asked = append(asked, fmt.Sprintf("f%d with %d steps left", i, left))
				continue
			}
			if got, want := judge(anon[i]), g.reaches(i); got != want {
				t.Fatalf("f%d captures a context: %v, want %v, after %v\n%s", i, got, want, asked, g.source())
			}
			asked = append(asked, fmt.Sprintf("f%d", i))
		}
	})
}

// TestClosureCallsDeriverOnEveryCall checks every closure that calls each of
// three functions at its start, in defer, both or not at all, against every
// one or two groups of them. The deriver is called when all of some group is,
// and only in defer when that takes a deferred call.
func TestClosureCallsDeriverOnEveryCall(t *testing.T) {
	t.Parallel()

	// A set of the functions has a bit for each. Closure i calls the set i%8
	// at its start and the set i/8 in defer.
	const names, sets = "ABC", 1 << 3
	var src strings.Builder
	src.WriteString("package p\n\nfunc A() {}\n\nfunc B() {}\n\nfunc C() {}\n\nfunc h() {\n")
	for i := range sets * sets {
		src.WriteString("\tgo func() {\n")
		for f := range len(names) {
			if i/sets>>f&1 == 1 {
				fmt.Fprintf(&src, "\t\tdefer %c()\n", names[f])
			}
			if i%sets>>f&1 == 1 {
				fmt.Fprintf(&src, "\t\t%c()\n", names[f])
			}
		}
		src.WriteString("\t}()\n")
	}
	src.WriteString("}\n")

	group := func(set int) (specs []funcspec.Spec) {
		for f := range len(names) {
			if set>>f&1 == 1 {
				specs = append(specs, funcspec.Spec{PkgPath: "p", FuncName: names[f : f+1]})
			}
		}
		return specs
	}
	for i, closure := range buildClosurePackage(t, src.String()).Func("h").AnonFuncs {
		start, deferred := i%sets, i/sets
		for a := 1; a < sets; a++ {
			for b := 1; b < sets; b++ {
				// Two groups that are the same are one.
				within := func(called int) bool { return a&^called == 0 || b&^called == 0 }
				want := ClosureDerivation{FoundAtStart: within(start)}
				want.FoundOnlyInDefer = !want.FoundAtStart && within(start|deferred)
				got := ClosureCallsDeriver(closure, &deriver.Matcher{OrGroups: [][]funcspec.Spec{group(a), group(b)}})
				if got != want {
					t.Fatalf("a closure that calls the set %03b, and %03b in defer, for the groups %03b and %03b: %+v, want %+v", start, deferred, a, b, got, want)
				}
			}
		}
	}
}
