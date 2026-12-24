import GoroutineCtx.Judge.Model

/-!
What goes wrong without each rule. In both, one of two values that a goroutine may run fails.
-/

namespace GoroutineCtx.Judge

def ofList (l : List G) : Prog := fun k => l.getD k (.leaf 2)

def verdict (rule : Rule) (l : List G) (g : G) : Option Nat :=
  (judge rule (ofList l) l.length g).map (·.1)

/-- Value 0 fails. It is judged inside a decorator that passes first, and then as it is (#403). -/
def decorated : List G := [.leaf 0]

theorem own_needed :
    verdict {} decorated (.all (.any (.node 0) (.leaf 2)) (.node 0)) = some 0 ∧
    verdict { own := false } decorated (.all (.any (.node 0) (.leaf 2)) (.node 0)) = some 2 := by
  decide

/-- Value 0 is value 1 or fails, and value 1 is value 0 (#408). -/
def cyclic : List G := [.all (.node 1) (.leaf 0), .node 0]

theorem again_needed :
    verdict {} cyclic (.all (.any (.node 0) (.leaf 2)) (.node 1)) = some 0 ∧
    verdict { again := false } cyclic (.all (.any (.node 0) (.leaf 2)) (.node 1)) = some 2 := by
  decide

end GoroutineCtx.Judge
