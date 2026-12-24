//declscope:namespace flow

package flow

import (
	"fmt"
	"go/ast"
	"go/importer"
	"go/parser"
	"go/token"
	"go/types"
	"slices"
	"strings"
	"testing"

	"golang.org/x/tools/go/ssa"
	"golang.org/x/tools/go/ssa/ssautil"
	"pgregory.net/rapid"

	"github.com/mpyw/goroutinectx/internal/ctxkind"
	"github.com/mpyw/goroutinectx/internal/progen"
)

// flowLiteralPolicy passes a literal that captures a context, asking the Flow
// it is given, as the policies of the checkers do.
//
//declscope:shared // closure_property_test.go judges closures by it
type flowLiteralPolicy struct {
	flow  *Flow
	kinds *ctxkind.Classifier
}

func (p *flowLiteralPolicy) Literal(fn *ssa.Function, _ Site) Verdict {
	if p.flow.ClosureCapturesContext(fn, p.kinds, p) {
		return Pass
	}
	return Fail
}

func (*flowLiteralPolicy) Call(*ssa.CallCommon) Verdict { return Unknown }

func (*flowLiteralPolicy) FactoryCall(*ssa.CallCommon) bool { return false }

func (*flowLiteralPolicy) Factory(*ssa.Function) bool { return false }

// flowQuestion is a question about a value. ask gives the answer, as text
// that is the same for the same answer.
type flowQuestion struct {
	name string
	ask  func(p *flowLiteralPolicy) string
}

// flowQuestions gives the questions about fn and the closures in it.
func flowQuestions(fn *ssa.Function) []flowQuestion {
	var questions []flowQuestion
	for _, b := range fn.Blocks {
		for _, instr := range b.Instrs {
			v, ok := instr.(ssa.Value)
			if !ok {
				continue
			}
			if _, isFunc := v.Type().Underlying().(*types.Signature); !isFunc {
				continue
			}
			name := fn.Name() + "." + v.Name()
			questions = append(questions,
				flowQuestion{"Sources of " + name, func(p *flowLiteralPolicy) string {
					sources, complete := p.flow.Sources(v)
					var names []string
					for _, s := range sources {
						names = append(names, fmt.Sprintf("%s %p", s.Value.Name(), s.Value))
					}
					slices.Sort(names)
					return fmt.Sprint(names, complete)
				}},
				flowQuestion{"Judge of " + name, func(p *flowLiteralPolicy) string {
					return fmt.Sprint(Judge(p.flow, p, v).Passes())
				}})
		}
	}
	for _, anon := range fn.AnonFuncs {
		questions = append(questions, flowQuestion{"ClosureCapturesContext of " + anon.Name(), func(p *flowLiteralPolicy) string {
			return fmt.Sprint(p.flow.ClosureCapturesContext(anon, p.kinds, p))
		}})
		questions = append(questions, flowQuestions(anon)...)
	}
	return questions
}

// flowImporter imports the packages the generated programs use, each once.
type flowImporter struct {
	fset *token.FileSet
	types.Importer
}

//declscope:shared // closure_property_test.go builds programs too
func newFlowImporter() *flowImporter {
	fset := token.NewFileSet()
	return &flowImporter{fset, importer.ForCompiler(fset, "source", nil)}
}

//declscope:shared // closure_property_test.go builds programs too
func (i *flowImporter) build(t *rapid.T, src string) *ssa.Package {
	file, err := parser.ParseFile(i.fset, "p.go", src, 0)
	if err != nil {
		t.Fatalf("%v\n%s", err, src)
	}
	pkg, _, err := ssautil.BuildPackage(&types.Config{Importer: i}, i.fset, types.NewPackage("p", "p"), []*ast.File{file}, 0)
	if err != nil {
		t.Fatalf("%v\n%s", err, src)
	}
	return pkg
}

// flowAskWithStepsLeft asks f a question that the bound on the work cuts
// short after left steps.
//
//declscope:shared // closure_property_test.go cuts questions too
func flowAskWithStepsLeft(f *Flow, left int, ask func()) {
	defer f.ask()()
	f.steps = resolvedMaxSteps - left
	ask()
}

// TestFlowRemembersWhatANewOneFinds checks that a Flow asked many questions,
// in any order, gives each the answer a new Flow gives. Some of them the
// bound on the work cuts short, and those leave nothing behind.
func TestFlowRemembersWhatANewOneFinds(t *testing.T) {
	t.Parallel()

	imports := newFlowImporter()
	rapid.Check(t, func(t *rapid.T) {
		src := progen.Write("p", progen.Analyze, progen.Func{Name: "f", Body: progen.Body(t)}).Text
		pkg := imports.build(t, src)
		kinds := ctxkind.New(pkg.Prog, nil, "", pkg.Pkg)
		// What a closure of a decorator is judged as differs inside a call
		// of the decorator and on its own.
		questions := slices.Concat(flowQuestions(pkg.Func("f")), flowQuestions(pkg.Func("decorate")), flowQuestions(pkg.Func("decorateCtx")))
		shared := &flowLiteralPolicy{flow: NewFlow(), kinds: kinds}
		var asked []string
		for _, q := range rapid.Permutation(questions).Draw(t, "order") {
			if rapid.IntRange(0, 2).Draw(t, "cut") == 0 {
				left := rapid.IntRange(0, 30).Draw(t, "steps left")
				flowAskWithStepsLeft(shared.flow, left, func() { q.ask(shared) })
				asked = append(asked, fmt.Sprintf("%s with %d steps left", q.name, left))
			}
			alone := &flowLiteralPolicy{flow: NewFlow(), kinds: kinds}
			want := q.ask(alone)
			got := q.ask(shared)
			if alone.flow.cuts > 0 {
				t.Fatalf("%s reached the bound in a small function\n%s", q.name, src)
			}
			if got != want {
				t.Fatalf("%s = %s, want %s, after\n%s\n%s", q.name, got, want, strings.Join(asked, "\n"), src)
			}
			asked = append(asked, q.name)
		}
	})
}

// flowCopySrc spawns a func in a struct copied twice, so that the question
// goes through the parts of the values stored.
const flowCopySrc = `package p

type holder struct{ in struct{ f func() } }

func h() {
	var a holder
	a.in.f = func() {}
	b := a
	c := b
	d := c.in
	sink(d.f)
	_, _, _ = &a, &b, &c
}

func sink(func()) {}
`

// TestFlowCutLeavesNothing cuts a question short after each number of steps,
// and checks that the same question then gives its full answer.
func TestFlowCutLeavesNothing(t *testing.T) {
	t.Parallel()

	v := judgeSinkArg(t, buildClosurePackage(t, flowCopySrc).Func("h"))
	want, complete := NewFlow().Sources(v)
	if !complete || len(want) != 1 {
		t.Fatalf("Sources = %v, %v, want the one literal", want, complete)
	}
	cut := 0
	for left := range 40 {
		f := NewFlow()
		flowAskWithStepsLeft(f, left, func() {
			if _, complete := f.Sources(v); !complete {
				cut++
			}
		})
		if got, complete := f.Sources(v); !complete || !slices.Equal(got, want) {
			t.Errorf("after a question with %d steps left, Sources = %v, %v, want %v", left, got, complete, want)
		}
	}
	if cut < 5 {
		t.Errorf("%d questions were cut short, want at least 5", cut)
	}
}
