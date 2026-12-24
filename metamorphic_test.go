package goroutinectx_test

import (
	"fmt"
	"go/ast"
	"go/importer"
	"go/parser"
	"go/token"
	"go/types"
	"maps"
	"slices"
	"strings"
	"testing"

	"golang.org/x/tools/go/analysis"
	"golang.org/x/tools/go/analysis/checker"
	"golang.org/x/tools/go/packages"
	"pgregory.net/rapid"

	"github.com/mpyw/goroutinectx"
	"github.com/mpyw/goroutinectx/internal/progen"
)

// metamorphicAnalyzer reports the sites of generated programs.
type metamorphicAnalyzer struct {
	fset     *token.FileSet
	imports  types.Importer
	analyzer *analysis.Analyzer
}

//declscope:shared // oracle_test.go analyzes generated programs too
func newMetamorphicAnalyzer(t testing.TB) *metamorphicAnalyzer {
	t.Helper()
	a, err := goroutinectx.New(goroutinectx.Config{})
	if err != nil {
		t.Fatal(err)
	}
	fset := token.NewFileSet()
	return &metamorphicAnalyzer{fset, importer.ForCompiler(fset, "source", nil), a}
}

// reported gives the sites of src the analyzer reports.
//
//declscope:shared // oracle_test.go analyzes generated programs too
func (m *metamorphicAnalyzer) reported(t rapid.TB, src progen.Source) map[string]bool {
	t.Helper()
	file, err := parser.ParseFile(m.fset, "p.go", src.Text, parser.ParseComments|parser.SkipObjectResolution)
	if err != nil {
		t.Fatalf("%v\n%s", err, src.Text)
	}
	info := &types.Info{
		Types: make(map[ast.Expr]types.TypeAndValue), Instances: make(map[*ast.Ident]types.Instance),
		Defs: make(map[*ast.Ident]types.Object), Uses: make(map[*ast.Ident]types.Object),
		Implicits: make(map[ast.Node]types.Object), Selections: make(map[*ast.SelectorExpr]*types.Selection),
		Scopes: make(map[ast.Node]*types.Scope), FileVersions: make(map[*ast.File]string),
	}
	conf := &types.Config{Importer: m.imports}
	pkg, err := conf.Check("p", m.fset, []*ast.File{file}, info)
	if err != nil {
		t.Fatalf("%v\n%s", err, src.Text)
	}
	graph, err := checker.Analyze([]*analysis.Analyzer{m.analyzer}, []*packages.Package{{
		ID: "p", Name: "p", PkgPath: "p", Fset: m.fset, Syntax: []*ast.File{file},
		Types: pkg, TypesInfo: info, TypesSizes: types.SizesFor("gc", "amd64"),
	}}, nil)
	if err != nil {
		t.Fatal(err)
	}
	sites := make(map[string]bool)
	for act := range graph.All() {
		if act.Err != nil {
			t.Fatalf("%v\n%s", act.Err, src.Text)
		}
		for _, d := range act.Diagnostics {
			line := m.fset.Position(d.Pos).Line
			site, ok := src.Sites[line]
			if !ok {
				t.Fatalf("a report on line %d, which starts no goroutine: %s\n%s", line, d.Message, src.Text)
			}
			sites[site] = true
		}
	}
	return sites
}

// metamorphicRewrites are rewrites of a function to one that does the same.
var metamorphicRewrites = []struct {
	name    string
	rewrite func(progen.Stmt) []progen.Stmt
}{
	// if c { a } else { b } to if !c { b } else { a }.
	{"swap branches", func(s progen.Stmt) []progen.Stmt {
		if s.Kind == progen.If {
			s.Negated = !s.Negated
			s.Body, s.Else = s.Else, s.Body
		}
		return []progen.Stmt{s}
	}},
	// go f() to t := f; go t().
	{"copy to a variable", metamorphicGo(func(spawn progen.Stmt, t progen.Var) []progen.Stmt {
		return []progen.Stmt{{Kind: progen.Declare, Var: t, Expr: spawn.Expr}, metamorphicRead(spawn, t)}
	})},
	// go f() to t := f; if c { t = t }; go t(), a Phi of one value.
	{"join one value", metamorphicGo(func(spawn progen.Stmt, t progen.Var) []progen.Stmt {
		u := progen.Var{Name: t.Name + "u"}
		read := &progen.Expr{Kind: progen.Read, Var: t}
		return []progen.Stmt{
			{Kind: progen.Declare, Var: t, Expr: spawn.Expr},
			{Kind: progen.Declare, Var: u, Expr: read},
			{Kind: progen.If, Body: []progen.Stmt{{Kind: progen.Assign, Var: u, Expr: read}}},
			metamorphicRead(spawn, u),
		}
	})},
	// go f() to func() { go f() }().
	{"start in a func literal called in place", metamorphicGo(func(spawn progen.Stmt, _ progen.Var) []progen.Stmt {
		return []progen.Stmt{{Kind: progen.InPlace, Body: []progen.Stmt{spawn}}}
	})},
	// go f() to if c {} else {}; { go f() }.
	{"start after a branch", metamorphicGo(func(spawn progen.Stmt, _ progen.Var) []progen.Stmt {
		return []progen.Stmt{{Kind: progen.If}, {Kind: progen.Block, Body: []progen.Stmt{spawn}}}
	})},
}

// metamorphicGo rewrites each go statement with rewrite, given a variable
// that no other one uses.
func metamorphicGo(rewrite func(progen.Stmt, progen.Var) []progen.Stmt) func(progen.Stmt) []progen.Stmt {
	return func(s progen.Stmt) []progen.Stmt {
		if s.Kind != progen.Go {
			return []progen.Stmt{s}
		}
		return []progen.Stmt{{Kind: progen.Block, Body: rewrite(s, progen.Var{Name: "t"})}}
	}
}

// metamorphicRead gives spawn running what v holds.
func metamorphicRead(spawn progen.Stmt, v progen.Var) progen.Stmt {
	spawn.Expr = &progen.Expr{Kind: progen.Read, Var: v}
	return spawn
}

// TestMetamorphicRewrites checks that a rewrite that changes nothing a
// function does changes no report (#297, #305, #354, #355, #403).
func TestMetamorphicRewrites(t *testing.T) {
	t.Parallel()

	for _, r := range metamorphicRewrites {
		t.Run(r.name, func(t *testing.T) {
			t.Parallel()

			m := newMetamorphicAnalyzer(t)
			rapid.Check(t, func(t *rapid.T) {
				body := progen.Body(t)
				before := progen.Write("p", progen.Analyze, progen.Func{Name: "f", Body: body})
				after := progen.Write("p", progen.Analyze, progen.Func{Name: "f", Body: progen.Map(body, r.rewrite)})
				was, is := m.reported(t, before), m.reported(t, after)
				if !maps.Equal(was, is) {
					t.Fatalf("reports %v, and %v once rewritten\n%s\n%s", metamorphicSites(was), metamorphicSites(is),
						metamorphicBody(before), metamorphicBody(after))
				}
			})
		})
	}
}

// TestMetamorphicOrder checks that the order of the functions of a package
// changes no report. They share a decorator, so what is remembered of it for
// one must hold for the others.
func TestMetamorphicOrder(t *testing.T) {
	t.Parallel()

	m := newMetamorphicAnalyzer(t)
	rapid.Check(t, func(t *rapid.T) {
		funcs := make([]progen.Func, 3)
		for i := range funcs {
			funcs[i] = progen.Func{Name: fmt.Sprintf("f%d", i), Body: progen.Body(t)}
		}
		before := progen.Write("p", progen.Analyze, funcs...)
		after := progen.Write("p", progen.Analyze, rapid.Permutation(funcs).Draw(t, "order")...)
		if was, is := m.reported(t, before), m.reported(t, after); !maps.Equal(was, is) {
			t.Fatalf("reports %v, and %v once reordered\n%s", metamorphicSites(was), metamorphicSites(is), metamorphicBody(before))
		}
	})
}

// TestMetamorphicInputs checks that the functions drawn have every kind of
// statement and func value, and go statements of both verdicts.
func TestMetamorphicInputs(t *testing.T) {
	t.Parallel()

	const funcs, floor = 200, 60
	gen := rapid.Custom(progen.Body)
	m := newMetamorphicAnalyzer(t)
	stmts, exprs := make(map[progen.StmtKind]int), make(map[progen.ExprKind]int)
	reported, passed := 0, 0
	for seed := range funcs {
		body := gen.Example(seed)
		progen.Map(body, func(s progen.Stmt) []progen.Stmt {
			stmts[s.Kind]++
			for e := s.Expr; e != nil; e = e.Arg {
				exprs[e.Kind]++
			}
			return nil
		})
		src := progen.Write("p", progen.Analyze, progen.Func{Name: "f", Body: body})
		n := len(m.reported(t, src))
		reported += n
		passed += len(src.Sites) - n
	}
	for kind := progen.Declare; kind <= progen.Go; kind++ {
		if stmts[kind] < floor {
			t.Errorf("%d statements of kind %d, want at least %d", stmts[kind], kind, floor)
		}
	}
	for kind := progen.Idle; kind <= progen.Wrapped; kind++ {
		if exprs[kind] < floor {
			t.Errorf("%d func values of kind %d, want at least %d", exprs[kind], kind, floor)
		}
	}
	if reported < floor || passed < floor {
		t.Errorf("%d go statements reported and %d passed, want at least %d of each", reported, passed, floor)
	}
}

func metamorphicSites(sites map[string]bool) []string { return slices.Sorted(maps.Keys(sites)) }

// metamorphicBody gives the generated functions of src, without what they
// call.
//
//declscope:shared // oracle_test.go prints generated programs too
func metamorphicBody(src progen.Source) string {
	_, body, _ := strings.Cut(src.Text, "\nfunc f")
	return "func f" + body
}
