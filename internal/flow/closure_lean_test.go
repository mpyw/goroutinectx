//go:build leanmodel

//declscope:namespace closure

package flow

import (
	"encoding/json"
	"fmt"
	"go/types"
	"slices"
	"strings"
	"testing"

	"golang.org/x/tools/go/ssa"
	"pgregory.net/rapid"

	"github.com/mpyw/goroutinectx/internal/ctxkind"
	"github.com/mpyw/goroutinectx/internal/leanmodel"
)

// closureDrawSource draws a function h with closures that call each other,
// directly, through a variable that holds one of two, or through a factory,
// and factories whose closures run what they are given and each other.
func closureDrawSource(t *rapid.T) string {
	var b strings.Builder
	b.WriteString("package p\n\nimport \"context\"\n")
	vars, factories := rapid.IntRange(1, 5).Draw(t, "vars"), rapid.IntRange(0, 3).Draw(t, "factories")
	index := func(n int, label string) int { return rapid.IntRange(0, n-1).Draw(t, label) }

	for k := range factories {
		fmt.Fprintf(&b, "\nfunc mk%d(p func()) func() {\n\treturn func() {\n", k)
		for range index(3, "factory statements") {
			if rapid.Bool().Draw(t, "runs the parameter") {
				b.WriteString("\t\tp()\n")
			} else {
				fmt.Fprintf(&b, "\t\tmk%d(func() {})()\n", index(factories, "factory"))
			}
		}
		b.WriteString("\t}\n}\n")
	}

	// A closure that is only mentioned is asked about in the same question, and
	// one that is called in a new one too. Some programs only mention them, as
	// a new question hides what the seen closures of one do.
	calls := rapid.Bool().Draw(t, "calls")
	literal := func(indent string, v int) {
		fmt.Fprintf(&b, "%sf%d = func() {\n", indent, v)
		for range index(3, "statements") + 1 {
			j := index(vars, "var")
			switch kind := index(4, "kind"); {
			case !calls || kind == 0:
				fmt.Fprintf(&b, "%s\t_ = f%d\n", indent, j)
			case kind == 1 && factories > 0:
				fmt.Fprintf(&b, "%s\tmk%d(f%d)()\n", indent, index(factories, "factory"), j)
			default:
				fmt.Fprintf(&b, "%s\tf%d()\n", indent, j)
			}
		}
		if index(4, "captures ctx") == 0 {
			b.WriteString(indent + "\t_ = ctx.Err()\n")
		}
		b.WriteString(indent + "}\n")
	}
	b.WriteString("\nfunc h(ctx context.Context, c bool) {\n")
	for v := range vars {
		fmt.Fprintf(&b, "\tvar f%d func()\n", v)
	}
	for v := range vars {
		if index(4, "form") > 0 {
			literal("\t", v)
			continue
		}
		b.WriteString("\tif c {\n")
		literal("\t\t", v)
		b.WriteString("\t} else {\n")
		literal("\t\t", v)
		b.WriteString("\t}\n")
	}
	b.WriteString("}\n")
	return b.String()
}

// closureModel gives the closures of a package to the Lean model, as
// proof/GoroutineCtx/Closure/Model.lean describes them.
type closureModel struct {
	t        *rapid.T
	flow     *Flow
	closures []*ssa.Function
	// factories are the named functions of the package.
	factories []*ssa.Function
}

func newClosureModel(t *rapid.T, pkg *ssa.Package) *closureModel {
	m := &closureModel{t: t, flow: NewFlow()}
	for name := range pkg.Members {
		if fn := pkg.Func(name); fn != nil && name != "init" {
			m.factories = append(m.factories, fn)
		}
	}
	slices.SortFunc(m.factories, func(a, b *ssa.Function) int { return strings.Compare(a.Name(), b.Name()) })
	var add func(fn *ssa.Function)
	add = func(fn *ssa.Function) {
		for _, anon := range fn.AnonFuncs {
			m.closures = append(m.closures, anon)
			add(anon)
		}
	}
	for _, fn := range m.factories {
		add(fn)
	}
	return m
}

type closureJSON = map[string]any

// all gives the judgement that every one of values passes, tried in order.
func (m *closureModel) all(values []Source) closureJSON {
	if len(values) == 0 {
		return closureJSON{"leaf": true}
	}
	first := m.value(values[0].Value)
	if len(values) == 1 {
		return first
	}
	return closureJSON{"and": []any{first, m.all(values[1:])}}
}

func (m *closureModel) value(v ssa.Value) closureJSON {
	sources, _ := m.flow.Sources(v)
	if len(sources) != 1 || sources[0].Value != v {
		return m.all(sources)
	}
	switch x := v.(type) {
	case *ssa.Parameter:
		return closureJSON{"param": slices.Index(m.factories, x.Parent())}
	case *ssa.Call:
		// What the factory is given, and then what it returns.
		factory := x.Call.StaticCallee()
		return closureJSON{"or": []any{
			m.value(x.Call.Args[0]),
			closureJSON{"within": []any{slices.Index(m.factories, factory), m.value(m.flow.Returns(factory)[0].Value)}},
		}}
	}
	if fn := sources[0].Func(); fn != nil && slices.Contains(m.closures, fn) {
		return closureJSON{"ask": slices.Index(m.closures, fn)}
	}
	m.t.Fatalf("a func value the model does not have: %v", v)
	return nil
}

// items gives what the closure fn is judged by, in order.
func (m *closureModel) items(fn *ssa.Function) []closureJSON {
	items := []closureJSON{}
	for _, fv := range fn.FreeVars {
		if fv.Name() == "ctx" {
			items = append(items, closureJSON{"judge": closureJSON{"leaf": true}})
			continue
		}
		sources, _ := m.flow.CapturedSources(fv)
		_, byRef := fv.Type().Underlying().(*types.Pointer)
		runs := closureRuns(fv, true)
		if runs && byRef {
			// closureReader.reads judges the value loaded first.
			items = append(items, closureJSON{"judge": m.all(sources)})
		}
		for _, s := range sources {
			if mc, ok := s.Value.(*ssa.MakeClosure); ok {
				items = append(items, closureJSON{"share": slices.Index(m.closures, mc.Fn.(*ssa.Function))})
			}
		}
		if runs {
			items = append(items, closureJSON{"judge": m.all(sources)})
		}
	}
	for site := range Runs(fn, RunOptions{}) {
		if call, ok := site.Call.Value.(*ssa.Call); ok {
			items = append(items, closureJSON{"judge": m.value(call)})
		}
	}
	return items
}

// TestClosureMatchesLean checks that ClosureCapturesContext gives the answers
// of the Lean model, which proof/GoroutineCtx/Closure proves right, and
// remembers the same verdicts, on closures and factories in any graph asked
// about in any order.
func TestClosureMatchesLean(t *testing.T) {
	t.Parallel()

	const programs = 2000
	type program struct {
		Src, Memo string
		Answers   []bool
	}
	imports := newFlowImporter()
	gen := rapid.Custom(func(t *rapid.T) program {
		src := closureDrawSource(t)
		pkg := imports.build(t, src)
		m := newClosureModel(t, pkg)
		kinds := ctxkind.New(pkg.Prog, nil, "", pkg.Pkg)
		p := &flowLiteralPolicy{flow: NewFlow(), kinds: kinds}

		asks := make([]int, len(m.closures))
		for i := range asks {
			asks[i] = i
		}
		asks = rapid.Permutation(asks).Draw(t, "asks")
		closures := []any{}
		for _, fn := range m.closures {
			closures = append(closures, m.items(fn))
		}
		answers := []bool{}
		for _, i := range asks {
			answers = append(answers, p.flow.ClosureCapturesContext(m.closures[i], kinds, p))
		}
		memo := []any{}
		for _, fn := range m.closures {
			if captures, ok := p.flow.captures[closureVerdictKey{closure: fn, kinds: kinds, funcs: p}]; ok {
				memo = append(memo, captures)
			} else {
				memo = append(memo, nil)
			}
		}
		request, err := json.Marshal(closureJSON{"fn": "closure", "closures": closures, "asks": asks})
		if err != nil {
			t.Fatal(err)
		}
		remembered, err := json.Marshal(memo)
		if err != nil {
			t.Fatal(err)
		}
		return program{src + "\n" + string(request), string(remembered), answers}
	})

	drawn := make([]program, programs)
	requests := make([]map[string]any, programs)
	for seed := range drawn {
		drawn[seed] = gen.Example(seed)
		_, request, _ := strings.Cut(drawn[seed].Src, "\n{\"asks\"")
		if err := json.Unmarshal([]byte("{\"asks\""+request), &requests[seed]); err != nil {
			t.Fatal(err)
		}
	}
	captures, others := 0, 0
	differs := make(map[string]int)
	for seed, line := range leanmodel.Ask(t, requests) {
		var model struct {
			Answers []bool            `json:"answers"`
			Memo    json.RawMessage   `json:"memo"`
			Without map[string][]bool `json:"without"`
		}
		if err := json.Unmarshal(line, &model); err != nil {
			t.Fatal(err)
		}
		if got := drawn[seed]; !slices.Equal(got.Answers, model.Answers) || got.Memo != string(model.Memo) {
			t.Fatalf("seed %d: answers %v and remembers %s, and the model %v and %s\n%s", seed, got.Answers, got.Memo, model.Answers, model.Memo, got.Src)
		}
		for _, answer := range model.Answers {
			if answer {
				captures++
			} else {
				others++
			}
		}
		for rule, answers := range model.Without {
			if !slices.Equal(answers, model.Answers) {
				differs[rule]++
			}
		}
	}
	// Each rule must be needed by some of the programs, or a bug in it would
	// pass.
	t.Logf("%d closures capture a context and %d do not; without a rule, wrong on %v programs", captures, others, differs)
	for rule, floor := range map[string]int{"low": 300, "seen": 4, "free": 200} {
		if differs[rule] < floor {
			t.Errorf("%d programs need the rule %s, want at least %d", differs[rule], rule, floor)
		}
	}
}
