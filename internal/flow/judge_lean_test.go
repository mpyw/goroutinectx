//go:build leanmodel

//declscope:namespace judge

package flow

import (
	"encoding/json"
	"testing"

	"pgregory.net/rapid"

	"github.com/mpyw/goroutinectx/internal/leanmodel"
)

// lean gives f as proof/Main.lean reads it.
func (f *judgeFormula) lean() map[string]any {
	switch f.op {
	case judgeLeaf:
		return map[string]any{"leaf": judgeRank(f.verdict)}
	case judgeNode:
		return map[string]any{"node": f.node}
	case judgeOpAll:
		return map[string]any{"all": []any{f.a.lean(), f.b.lean()}}
	}
	return map[string]any{"any": []any{f.a.lean(), f.b.lean()}}
}

// TestJudgementMatchesLean checks that a judgement gives the verdict of the
// Lean model, which proof/GoroutineCtx/Judge proves right, and ends knowing
// the same verdicts and bounds.
func TestJudgementMatchesLean(t *testing.T) {
	t.Parallel()

	const graphs = 20000
	gen := rapid.Custom(judgeDrawGraph)
	drawn := make([]judgeGraph, graphs)
	requests := make([]map[string]any, graphs)
	for seed := range drawn {
		g := gen.Example(seed)
		nodes := []any{}
		for _, f := range g.nodes {
			nodes = append(nodes, f.lean())
		}
		drawn[seed] = g
		requests[seed] = map[string]any{"fn": "judge", "nodes": nodes, "root": g.root.lean()}
	}
	verdicts := make(map[int]int)
	differs := make(map[string]int)
	for seed, line := range leanmodel.Ask(t, requests) {
		var model struct {
			Verdict int            `json:"verdict"`
			Judged  []*int         `json:"judged"`
			Bounds  []int          `json:"bounds"`
			Without map[string]int `json:"without"`
		}
		if err := json.Unmarshal(line, &model); err != nil {
			t.Fatal(err)
		}
		verdict, j, values := drawn[seed].judge()
		same := judgeRank(verdict) == model.Verdict && len(model.Judged) == len(values)
		for i, v := range values {
			if !same {
				break
			}
			key := judgedKey{v: v}
			judged, ok := j.judged[key]
			same = ok == (model.Judged[i] != nil) && (!ok || judgeRank(judged) == *model.Judged[i])
			bound, ok := j.bounds[key]
			if !ok {
				bound = Pass
			}
			same = same && judgeRank(bound) == model.Bounds[i]
		}
		if !same {
			request, _ := json.Marshal(requests[seed])
			t.Fatalf("seed %d: the verdict is %d, and the model says %s\n%s", seed, judgeRank(verdict), line, request)
		}
		verdicts[model.Verdict]++
		for rule, without := range model.Without {
			if without != model.Verdict {
				differs[rule]++
			}
		}
	}
	// Each rule must be needed by some of the graphs, or a bug in it would
	// pass.
	t.Logf("the verdicts are %v; without a rule, wrong on %v graphs", verdicts, differs)
	for _, rule := range []string{"own", "again"} {
		if differs[rule] < 100 {
			t.Errorf("%d graphs need the rule %s, want at least 100", differs[rule], rule)
		}
	}
}
