//declscope:namespace judge

package flow

import (
	"slices"
	"testing"

	"golang.org/x/tools/go/ssa"
	"pgregory.net/rapid"
)

// judgeFormula is what a value is judged by: a verdict, another value, or the
// worse or the better of two formulas.
type judgeFormula struct {
	op      judgeOp
	verdict Verdict
	node    int
	a, b    *judgeFormula
}

type judgeOp int

const (
	judgeLeaf judgeOp = iota
	judgeNode
	judgeOpAll
	judgeOpAny
)

func judgeDrawFormula(t *rapid.T, nodes, depth int) *judgeFormula {
	ops := []judgeOp{judgeLeaf, judgeNode, judgeNode, judgeNode}
	if depth > 0 {
		ops = []judgeOp{judgeNode, judgeOpAll, judgeOpAll, judgeOpAny}
	}
	f := &judgeFormula{op: rapid.SampledFrom(ops).Draw(t, "op")}
	switch f.op {
	case judgeLeaf:
		f.verdict = rapid.SampledFrom([]Verdict{Fail, FailDeferOnly, Pass}).Draw(t, "verdict")
	case judgeNode:
		f.node = rapid.IntRange(0, nodes-1).Draw(t, "node")
	default:
		f.a, f.b = judgeDrawFormula(t, nodes, depth-1), judgeDrawFormula(t, nodes, depth-1)
	}
	return f
}

// verdictBy gives the verdict of f, node giving that of each value.
func (f *judgeFormula) verdictBy(node func(int) Verdict) Verdict {
	each := func(f *judgeFormula) Verdict { return f.verdictBy(node) }
	switch f.op {
	case judgeLeaf:
		return f.verdict
	case judgeNode:
		return node(f.node)
	case judgeOpAll:
		return judgeAll([]*judgeFormula{f.a, f.b}, each)
	}
	return judgeAny([]*judgeFormula{f.a, f.b}, each)
}

// judgeGraph is a formula to judge, and that of each value it is made of.
type judgeGraph struct {
	root  *judgeFormula
	nodes []*judgeFormula
}

// judgeDrawGraph draws few values, and more parts that must all pass than
// ones that need one to, so that a cycle often fails late.
func judgeDrawGraph(t *rapid.T) judgeGraph {
	nodes := make([]*judgeFormula, rapid.IntRange(2, 4).Draw(t, "nodes"))
	for i := range nodes {
		nodes[i] = judgeDrawFormula(t, len(nodes), 2)
	}
	return judgeGraph{judgeDrawFormula(t, len(nodes), 3), nodes}
}

// judge gives the verdict of a judgement about g, and the judgement. values
// are the keys of the nodes.
func (g judgeGraph) judge() (verdict Verdict, j *judgement, values []ssa.Value) {
	for range g.nodes {
		values = append(values, new(ssa.Alloc))
	}
	j = newJudgement(NewFlow(), nil, SiteSpawned)
	var node func(i int) Verdict
	node = func(i int) Verdict {
		return j.once(values[i], func() Verdict { return g.nodes[i].verdictBy(node) })
	}
	return j.settle(func() Verdict { return g.root.verdictBy(node) }), j, values
}

// settled gives the verdict of g by its definition: every value passes,
// until its formula says otherwise.
func (g judgeGraph) settled() Verdict {
	verdicts := slices.Repeat([]Verdict{Pass}, len(g.nodes))
	node := func(i int) Verdict { return verdicts[i] }
	for changed := true; changed; {
		changed = false
		for i, f := range g.nodes {
			if v := f.verdictBy(node); v != verdicts[i] {
				verdicts[i], changed = v, true
			}
		}
	}
	return g.root.verdictBy(node)
}

// mirrored gives f with the two sides of each part swapped.
func (f *judgeFormula) mirrored() *judgeFormula {
	if f.a == nil {
		return f
	}
	return &judgeFormula{op: f.op, a: f.b.mirrored(), b: f.a.mirrored()}
}

// TestJudgementOnGraphs checks that a judgement about values made from each
// other, in cycles too, gives the verdict that its definition gives (#403,
// #408), in either order.
func TestJudgementOnGraphs(t *testing.T) {
	t.Parallel()

	rapid.Check(t, func(t *rapid.T) {
		g := judgeDrawGraph(t)
		want := g.settled()
		if got, _, _ := g.judge(); got != want {
			t.Fatalf("the verdict is %d, want %d", got, want)
		}
		mirror := judgeGraph{root: g.root.mirrored()}
		for _, f := range g.nodes {
			mirror.nodes = append(mirror.nodes, f.mirrored())
		}
		if got, _, _ := mirror.judge(); got != want {
			t.Fatalf("the verdict is %d with every two sides swapped, want %d", got, want)
		}
	})
}
