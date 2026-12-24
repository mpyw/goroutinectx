/-!
The model of `judgement` in `internal/flow/judge.go`: the verdict of a func value that may be
made from other ones, in a cycle too, with what is remembered in one question.

A value is judged by a formula: all of its sources must pass (`G.all`, which is `judgeAll`), or
one of what a factory is given and returns (`G.any`, which is `judgeAny`). A verdict is its rank
(`judgeRank`): 0 is `Fail`, 1 is `FailDeferOnly`, and 2 is `Pass` and `Unknown`.

Left out:

- How a value is taken apart. Its formula is given
- What the policy says of a func literal. It is a leaf. A literal that the policy judges by a new
  question about the same values is a question of its own there
- What the key of a value holds. A key is a number here, with one formula. In the analyzer a key
  is a value and the innermost call followed, and a parameter also looks at the calls further out
  (`Flow.called`). They differ only when a factory's own body is judged and calls it again
-/

namespace GoroutineCtx.Judge

inductive G where
  /-- A verdict that depends on no other value. -/
  | leaf (rank : Nat)
  /-- The verdict of the value `k`. -/
  | node (k : Nat)
  /-- The worse of two. -/
  | all (a b : G)
  /-- The better of two. -/
  | any (a b : G)
  deriving Repr, DecidableEq

/-- The formula of each value. -/
abbrev Prog := Nat → G

/-! ### What is true -/

/-- `g` ranks below `t`, when `h` says which values do. -/
def G.Below (h : Nat → Prop) (t : Nat) : G → Prop
  | .leaf r => r < t
  | .node k => h k
  | .all a b => a.Below h t ∨ b.Below h t
  | .any a b => a.Below h t ∧ b.Below h t

/-- The value `k` ranks below `t` by a derivation of height at most `n`. -/
def BelowIn (p : Prog) (t : Nat) : Nat → Nat → Prop
  | 0, _ => False
  | n + 1, k => (p k).Below (BelowIn p t n) t

/-- The value `k` ranks below `t`, by a reason at the end of some path. A cycle alone gives
none, so it passes. -/
def Bad (p : Prog) (t k : Nat) : Prop := ∃ n, BelowIn p t n k

/-- `r` is the verdict of `g`. -/
def Right (p : Prog) (g : G) (r : Nat) : Prop :=
  r ≤ 2 ∧ ∀ t, 0 < t → t ≤ 2 → (r < t ↔ g.Below (Bad p t) t)

/-! ### What the analyzer does -/

/-- The rules on what to remember. The analyzer has both. -/
structure Rule where
  /-- A value judged before gives its verdict, not a pass (#403). -/
  own : Bool := true
  /-- Judge again when a verdict taken from a bound was too good (#408). -/
  again : Bool := true

/-- What one round knows. -/
structure St where
  /-- `j.judged` -/
  judged : Nat → Option Nat := fun _ => none
  /-- The values whose bound was taken (`j.judging`, which forgets one once it is judged). -/
  taken : Nat → Bool := fun _ => false
  /-- `j.bounds` -/
  bounds : Nat → Nat
  /-- `j.stale` -/
  stale : Bool := false
  /-- The fuel ran out. It never does (`settle_right`). -/
  out : Bool := false

def set {α : Type} (f : Nat → α) (k : Nat) (a : α) : Nat → α := fun x => if x = k then a else f x

abbrev Visitor := Nat → St → Nat × St

def eval (v : Visitor) : G → St → Nat × St
  | .leaf r, s => (min r 2, s)
  | .node k, s => v k s
  | .all a b, s =>
    let r := eval v a s
    if r.1 = 0 then r else
      let q := eval v b r.2
      (min r.1 q.1, q.2)
  | .any a b, s =>
    let r := eval v a s
    if r.1 = 2 then r else
      let q := eval v b r.2
      (max r.1 q.1, q.2)

/-- What is left once the formula of `k` gave `r`. -/
def finish (k : Nat) (r : Nat × St) : Nat × St :=
  (r.1, { r.2 with
    judged := set r.2.judged k (some r.1)
    bounds := if r.1 < r.2.bounds k then set r.2.bounds k r.1 else r.2.bounds
    stale := r.2.stale || (decide (r.1 < r.2.bounds k) && r.2.taken k) })

/-- `judgement.once`. `stack` holds the values being judged. -/
def once (rule : Rule) (p : Prog) : Nat → List Nat → Visitor
  | fuel, stack, k, s =>
    match s.judged k with
    | some r => (if rule.own then r else 2, s)
    | none =>
      if k ∈ stack then (s.bounds k, { s with taken := set s.taken k true })
      else match fuel with
        | 0 => (2, { s with out := true })
        | fuel + 1 => finish k (eval (once rule p fuel (k :: stack)) (p k) s)

/-- `judgement.settle`: rounds until none is stale, `rounds` at most. The state is that of the
last round. -/
def settle (rule : Rule) (p : Prog) (fuel : Nat) : Nat → (Nat → Nat) → G → Option (Nat × St)
  | 0, _, _ => none
  | rounds + 1, bounds, g =>
    let r := eval (once rule p fuel []) g { bounds }
    if r.1 = 0 ∨ r.2.stale = false ∨ rule.again = false then some r
    else settle rule p fuel rounds r.2.bounds g

/-- The verdict of `g`, made from the values below `n`. -/
def judge (rule : Rule) (p : Prog) (n : Nat) (g : G) : Option (Nat × St) :=
  settle rule p n (2 * n + 1) (fun _ => 2) g

end GoroutineCtx.Judge
