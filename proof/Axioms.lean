import GoroutineCtx

-- verify.sh reads what these print: each theorem may rest only on Lean's
-- standard axioms, so none of them is proved with sorry.
#print axioms GoroutineCtx.Closure.answers_cuts
#print axioms GoroutineCtx.Closure.answers_cuts_le
#print axioms GoroutineCtx.Closure.answers_exact
#print axioms GoroutineCtx.Closure.answers_length
#print axioms GoroutineCtx.Closure.answers_right
#print axioms GoroutineCtx.Closure.ask_exact
#print axioms GoroutineCtx.Closure.ask_spec
#print axioms GoroutineCtx.Closure.captures_of_item
#print axioms GoroutineCtx.Closure.cuts_needed
#print axioms GoroutineCtx.Closure.depthOf_none
#print axioms GoroutineCtx.Closure.esc_mono
#print axioms GoroutineCtx.Closure.evalG_cuts
#print axioms GoroutineCtx.Closure.evalG_spec
#print axioms GoroutineCtx.Closure.evalItem_spec
#print axioms GoroutineCtx.Closure.evalItems_cuts
#print axioms GoroutineCtx.Closure.evalItems_spec
#print axioms GoroutineCtx.Closure.Excuse.imp
#print axioms GoroutineCtx.Closure.finish_spec
#print axioms GoroutineCtx.Closure.free_needed
#print axioms GoroutineCtx.Closure.G.holds_finite
#print axioms GoroutineCtx.Closure.G.holds_mono
#print axioms GoroutineCtx.Closure.holdsIn_height
#print axioms GoroutineCtx.Closure.holdsIn_mono
#print axioms GoroutineCtx.Closure.Item.holds_mono
#print axioms GoroutineCtx.Closure.known_cuts
#print axioms GoroutineCtx.Closure.known_none
#print axioms GoroutineCtx.Closure.known_spec
#print axioms GoroutineCtx.Closure.length_le_of_lt
#print axioms GoroutineCtx.Closure.low_needed
#print axioms GoroutineCtx.Closure.onStack_le
#print axioms GoroutineCtx.Closure.onStack_low
#print axioms GoroutineCtx.Closure.onStack_mem
#print axioms GoroutineCtx.Closure.onStack_of_depthOf
#print axioms GoroutineCtx.Closure.onStack_of_mem
#print axioms GoroutineCtx.Closure.seen_needed
#print axioms GoroutineCtx.Closure.visit_cuts
#print axioms GoroutineCtx.Closure.visit_spec
