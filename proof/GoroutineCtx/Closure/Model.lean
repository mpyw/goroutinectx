/-!
The model of `closureCaptures` in `internal/flow/closure.go`: whether a closure captures a
context, asked on a graph of closures that may capture each other, with what the analyzer
remembers.

A closure is a list of items, tried in order until one holds. An item is a closure it captures,
asked within the same question (`Item.share`, which is `closureHoldsCapturing`), or a judgement
that may ask new questions (`Item.judge`, which is `runsPassing` and the rest of what
`flow.Judge` decides).

Left out:

- What a closure reads from SSA. Its items are given
- How a judgement is made. It is a formula of and, or, and questions, so a rule that passes
  because a question fails is not in the model
- A parameter that passes by what the innermost call gives it (`Flow.called` keeps the calls).
  Here a parameter only stops passing inside a factory
-/

namespace GoroutineCtx.Closure

/-- What one judgement asks. -/
inductive G where
  /-- An answer that depends on no closure. -/
  | leaf (b : Bool)
  /-- An answer that the bound on the work cut short: what it gave, and what it would have given. -/
  | cut (got want : Bool)
  /-- A parameter of factory `f`. It passes, but not inside a call of `f` that is followed. -/
  | param (f : Nat)
  /-- A new question about closure `c`. -/
  | ask (c : Nat)
  | and (a b : G)
  | or (a b : G)
  /-- `g`, judged inside a call of factory `f`. -/
  | within (f : Nat) (g : G)
  deriving Repr, DecidableEq

inductive Item where
  | share (c : Nat)
  | judge (g : G)
  deriving Repr, DecidableEq

/-- The items of each closure. -/
abbrev Prog := Nat → List Item

/-! ### What is true -/

/-- `g` holds inside the factories `m`, when `h` says which closures do. -/
def G.Holds (h : List Nat → Nat → Prop) : List Nat → G → Prop
  | _, .leaf b => b = true
  | _, .cut _ want => want = true
  | m, .param f => f ∉ m
  | m, .ask c => h m c
  | m, .and a b => a.Holds h m ∧ b.Holds h m
  | m, .or a b => a.Holds h m ∨ b.Holds h m
  | m, .within f g => g.Holds h (f :: m)

def Item.Holds (h : List Nat → Nat → Prop) (m : List Nat) : Item → Prop
  | .share c => h m c
  | .judge g => g.Holds h m

/-- Closure `c` captures a context by a derivation of height at most `n`. -/
def HoldsIn (p : Prog) : Nat → List Nat → Nat → Prop
  | 0, _, _ => False
  | n + 1, m, c => ∃ i ∈ p c, i.Holds (HoldsIn p n) m

/-- Closure `c` captures a context, inside the factories `m`. A cycle alone gives none. -/
def Captures (p : Prog) (m : List Nat) (c : Nat) : Prop := ∃ n, HoldsIn p n m c

/-! ### What the analyzer does -/

/-- The rules on what to remember. The analyzer has all of them. -/
structure Rule where
  /-- Leave out a verdict cut at a closure further out (`f.closureLow >= depth`). -/
  low : Bool := true
  /-- A closure seen before in the question, with no verdict remembered, cuts at everything. -/
  seen : Bool := true
  /-- Remember and read no verdict inside a factory (`free`). -/
  free : Bool := true
  /-- Leave out a verdict that the bound on the work cut short (`f.cuts == cuts`). -/
  cuts : Bool := true

structure St where
  /-- `f.captures` -/
  memo : Nat → Option Bool := fun _ => none
  /-- The `seen` of the question. -/
  seen : List Nat := []
  /-- `f.closureLow`: the lowest depth that a verdict was cut at. -/
  low : Nat
  /-- `f.cuts` -/
  cuts : Nat := 0

/-- The closures being judged, the innermost first, each with the factories it is judged in.
The analyzer keeps only the depth of each closure (`f.closures`). -/
abbrev Stack := List (Nat × List Nat)

/-- The depth of `c` on the stack. The outermost closure has depth 1. -/
def depthOf : Stack → Nat → Option Nat
  | [], _ => none
  | x :: s, c => if x.1 = c then some (s.length + 1) else depthOf s c

abbrev Visitor := List Nat → Nat → St → Bool × St

/-- A new question, with nothing seen (`ClosureCapturesContext`). -/
def ask (v : Visitor) : Visitor := fun m c s =>
  let r := v m c { s with seen := [] }
  (r.1, { r.2 with seen := s.seen })

def evalG (v : Visitor) : List Nat → G → St → Bool × St
  | _, .leaf b, s => (b, s)
  | _, .cut got _, s => (got, { s with cuts := s.cuts + 1 })
  | m, .param f, s => (!m.contains f, s)
  | m, .ask c, s => ask v m c s
  | m, .and a b, s =>
    let r := evalG v m a s
    if r.1 then evalG v m b r.2 else r
  | m, .or a b, s =>
    let r := evalG v m a s
    if r.1 then r else evalG v m b r.2
  | m, .within f g, s => evalG v (f :: m) g s

def evalItem (v : Visitor) (m : List Nat) : Item → St → Bool × St
  | .share c, s => v m c s
  | .judge g, s => evalG v m g s

def evalItems (v : Visitor) (m : List Nat) : List Item → St → Bool × St
  | [], s => (false, s)
  | i :: is, s =>
    let r := evalItem v m i s
    if r.1 then r else evalItems v m is r.2

/-- The answer to a question about `c` that needs no look at its items. -/
def known (rule : Rule) (stack : Stack) (m : List Nat) (c : Nat) (s : St) : Option (Bool × St) :=
  let free := !rule.free || m.isEmpty
  match depthOf stack c with
  | some d => some (false, { s with low := min s.low d })
  | none =>
    if c ∈ s.seen then
      if s.memo c = some false ∧ free = true ∨ rule.seen = false then some (false, s)
      else some (false, { s with low := 0 })
    else if free = true then (s.memo c).map fun b => (b, s)
    else none

/-- The `f.closureLow` to go back to. At the outermost closure, one left by an earlier question
does not count. -/
def outerLow (top : Nat) (stack : Stack) (s : St) : Nat := if stack.isEmpty then top else s.low

/-- What is left once the items of `c` gave `r`: `s` is the state before them. -/
def finish (rule : Rule) (top : Nat) (stack : Stack) (m : List Nat) (c : Nat) (s : St)
    (r : Bool × St) : Bool × St :=
  if stack.length + 1 ≤ r.2.low ∨ rule.low = false then
    let memo :=
      if (rule.free = false ∨ m = []) ∧ (rule.cuts = false ∨ r.2.cuts = s.cuts) then
        fun x => if x = c then some r.1 else r.2.memo x
      else r.2.memo
    (r.1, { r.2 with memo, low := outerLow top stack s })
  else (r.1, { r.2 with low := min (outerLow top stack s) r.2.low })

/-- `closureCaptures`. `fuel` bounds the closures on the stack. With as many as there are
closures, it never runs out (`visit_cuts`). When it does, that counts as a cut. `top` is
`closureUnheld`. -/
def visit (rule : Rule) (p : Prog) (top : Nat) : Nat → Stack → Visitor
  | fuel, stack, m, c, s =>
    match known rule stack m c s, fuel with
    | some r, _ => r
    | none, 0 => (false, { s with cuts := s.cuts + 1 })
    | none, fuel + 1 =>
      finish rule top stack m c s
        (evalItems (visit rule p top fuel ((c, m) :: stack)) m (p c)
          { s with seen := c :: s.seen, low := top })

/-- The answers to questions asked one after the other in one pass. -/
def answers (rule : Rule) (p : Prog) (top fuel : Nat) : List Nat → St → List Bool × St
  | [], s => ([], s)
  | c :: cs, s =>
    let r := ask (visit rule p top fuel []) [] c s
    let rest := answers rule p top fuel cs r.2
    (r.1 :: rest.1, rest.2)

end GoroutineCtx.Closure
