import GoroutineCtx.Closure.Model

/-!
What goes wrong without each rule on what to remember. Each theorem but the last is one small
graph, and the answers to two questions asked in turn. The last answer is wrong without the rule, and the same
question asked first gets the right one.
-/

namespace GoroutineCtx.Closure

def ofList (l : List (List Item)) : Prog := fun c => l.getD c []

def asked (rule : Rule) (l : List (List Item)) (qs : List Nat) : List Bool :=
  (answers rule (ofList l) 1000 l.length qs { low := 1000 }).1

/-- 0 runs 1, and then itself holds a context. 1 runs 0. -/
def cycle : List (List Item) := [[.judge (.ask 1), .judge (.leaf true)], [.judge (.ask 0)]]

theorem low_needed : asked {} cycle [0, 1] = [true, true] ∧
    asked { low := false } cycle [0, 1] = [true, false] := by decide

/-- 0 holds 1 and 2, and then a context. 1 holds 0. 2 holds 1, which was seen by then. -/
def shared : List (List Item) :=
  [[.share 1, .share 2, .judge (.leaf true)], [.share 0], [.share 1]]

theorem seen_needed : asked {} shared [0, 2] = [true, true] ∧
    asked { seen := false } shared [0, 2] = [true, false] := by decide

/-- 0 runs 1 inside factory 7, whose parameter 1 runs. -/
def factory : List (List Item) := [[.judge (.within 7 (.ask 1))], [.judge (.param 7)]]

theorem free_needed : asked {} factory [0, 1] = [false, true] ∧
    asked { free := false } factory [0, 1] = [false, false] := by decide

/-- 0 holds a context, and the bound cuts its judgement short. -/
def bounded : List (List Item) := [[.judge (.cut false true)]]

/-- The answer is wrong either way. Only without the rule is it remembered. -/
theorem cuts_needed : Captures (ofList bounded) [] 0 ∧
    (answers {} (ofList bounded) 1000 1 [0] { low := 1000 }).2.memo 0 = none ∧
    (answers { cuts := false } (ofList bounded) 1000 1 [0] { low := 1000 }).2.memo 0 = some false :=
  ⟨⟨1, _, List.mem_singleton.mpr rfl, rfl⟩, by decide, by decide⟩

end GoroutineCtx.Closure
