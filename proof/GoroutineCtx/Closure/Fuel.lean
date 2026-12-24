import GoroutineCtx.Closure.Exact

/-!
The fuel of `visit` never runs out: with as many steps as there are closures, the only cuts are
those of the bound on the work, which are in the program (`G.cut`). So on a program without one
the answers of a pass are right with no condition left (`answers_right`).
-/

namespace GoroutineCtx.Closure

/-- `g` asks about closures below `n` only, and no bound cuts it short. -/
def G.Within (n : Nat) : G → Prop
  | .cut _ _ => False
  | .ask c => c < n
  | .and a b => a.Within n ∧ b.Within n
  | .or a b => a.Within n ∧ b.Within n
  | .within _ g => g.Within n
  | _ => True

def Item.Within (n : Nat) : Item → Prop
  | .share c => c < n
  | .judge g => g.Within n

/-- The closures are those below `n`. -/
def Closed (n : Nat) (p : Prog) : Prop := ∀ c, c < n → ∀ i ∈ p c, i.Within n

theorem length_le_of_lt : ∀ (n : Nat) (l : List Nat), l.Nodup → (∀ x ∈ l, x < n) → l.length ≤ n
  | 0, [], _, _ => Nat.le_refl _
  | 0, x :: _, _, h => absurd (h x List.mem_cons_self) (by omega)
  | n + 1, l, hd, h => by
    have ih := length_le_of_lt n (l.erase n) (hd.erase n) (fun x hx => by
      have hx := hd.mem_erase_iff.mp hx
      have := h x hx.2
      have := hx.1
      omega)
    by_cases hn : n ∈ l
    · have := List.length_erase_of_mem hn
      omega
    · rw [List.erase_of_not_mem hn] at ih
      omega

theorem depthOf_none : ∀ {s : Stack} {c : Nat}, depthOf s c = none → c ∉ s.map Prod.fst
  | [], _, _ => by simp
  | y :: s, c, h => by
    unfold depthOf at h
    split at h
    · cases h
    · rename_i hy
      have := depthOf_none h
      simp only [List.map_cons, List.mem_cons, not_or]
      exact ⟨fun e => hy e.symm, this⟩

theorem known_cuts {rule : Rule} {stack : Stack} {m : List Nat} {c : Nat} {s : St}
    {r : Bool × St} (h : known rule stack m c s = some r) : r.2.cuts = s.cuts := by
  unfold known at h
  dsimp only at h
  split at h
  · injection h with h; rw [← h]
  · split at h
    · split at h <;> (injection h with h; rw [← h])
    · split at h
      · cases hb : s.memo c with
        | none => rw [hb] at h; cases h
        | some b => rw [hb] at h; injection h with h; rw [← h]
      · cases h

theorem known_none {rule : Rule} {stack : Stack} {m : List Nat} {c : Nat} {s : St}
    (h : known rule stack m c s = none) : depthOf stack c = none := by
  unfold known at h
  dsimp only at h
  split at h
  · cases h
  · rename_i h'; exact h'

theorem evalG_cuts {v : Visitor} {n : Nat} (hv : ∀ m c s, c < n → (v m c s).2.cuts = s.cuts)
    (g : G) : ∀ (m : List Nat) (s : St), g.Within n → (evalG v m g s).2.cuts = s.cuts := by
  induction g with
  | leaf _ => intro _ _ _; rfl
  | param _ => intro _ _ _; rfl
  | cut _ _ => intro _ _ h; exact h.elim
  | ask c => intro m s h; exact hv m c _ h
  | and a b iha ihb =>
    intro m s h
    simp only [evalG]
    split
    · rw [ihb m _ h.2, iha m s h.1]
    · exact iha m s h.1
  | or a b iha ihb =>
    intro m s h
    simp only [evalG]
    split
    · exact iha m s h.1
    · rw [ihb m _ h.2, iha m s h.1]
  | within f g ih => intro m s h; exact ih (f :: m) s h

theorem evalItems_cuts {v : Visitor} {n : Nat} (hv : ∀ m c s, c < n → (v m c s).2.cuts = s.cuts)
    (m : List Nat) : ∀ (is : List Item) (s : St), (∀ i ∈ is, i.Within n) →
    (evalItems v m is s).2.cuts = s.cuts
  | [], _, _ => rfl
  | i :: is, s, h => by
    have h1 : (evalItem v m i s).2.cuts = s.cuts := by
      have hi := h i List.mem_cons_self
      cases i with
      | share c => exact hv m c s hi
      | judge g => exact evalG_cuts hv g m s hi
    simp only [evalItems]
    split
    · exact h1
    · rw [evalItems_cuts hv m is _ (fun j hj => h j (List.mem_cons_of_mem _ hj)), h1]

theorem visit_cuts {rule : Rule} {p : Prog} {top n : Nat} (hp : Closed n p) :
    ∀ (fuel : Nat) (stack : Stack), fuel + stack.length = n → (stack.map Prod.fst).Nodup →
    (∀ x ∈ stack.map Prod.fst, x < n) → ∀ m c s, c < n →
    (visit rule p top fuel stack m c s).2.cuts = s.cuts
  | fuel, stack, hf, hd, hl, m, c, s, hc => by
    cases hk : known rule stack m c s with
    | some r =>
      have e : visit rule p top fuel stack m c s = r := by
        cases fuel <;> (unfold visit; rw [hk])
      rw [e]
      exact known_cuts hk
    | none =>
      have off := depthOf_none (known_none hk)
      have hd' : (((c, m) :: stack).map Prod.fst).Nodup := by
        simp only [List.map_cons, List.nodup_cons]
        exact ⟨off, hd⟩
      have hl' : ∀ x ∈ ((c, m) :: stack).map Prod.fst, x < n := by
        intro x hx
        simp only [List.map_cons] at hx
        cases List.mem_cons.mp hx with
        | inl e => rw [e]; exact hc
        | inr hx => exact hl x hx
      cases fuel with
      | zero =>
        have := length_le_of_lt n _ hd' hl'
        simp only [List.length_map, List.length_cons] at this
        omega
      | succ fuel =>
        have hf' : fuel + ((c, m) :: stack).length = n := by
          simp only [List.length_cons]; omega
        have ih := visit_cuts (rule := rule) (top := top) hp fuel ((c, m) :: stack) hf' hd' hl'
        unfold visit
        rw [hk]
        have h := evalItems_cuts ih m (p c) { s with seen := c :: s.seen, low := top } (hp c hc)
        dsimp only
        unfold finish
        split <;> exact h

theorem answers_cuts {rule : Rule} {p : Prog} {top n : Nat} (hp : Closed n p) :
    ∀ (qs : List Nat) (s : St), (∀ c ∈ qs, c < n) →
    (answers rule p top n qs s).2.cuts = s.cuts
  | [], _, _ => rfl
  | c :: qs, s, h => by
    have h1 : (ask (visit rule p top n []) [] c s).2.cuts = s.cuts :=
      visit_cuts hp n [] (by simp) List.nodup_nil (fun _ h => by cases h) [] c _
        (h c List.mem_cons_self)
    simp only [answers]
    rw [answers_cuts hp qs _ (fun d hd => h d (List.mem_cons_of_mem _ hd)), h1]

/-- A pass that asks any questions about `n` closures answers each with whether the closure
captures a context. -/
theorem answers_right {p : Prog} {n : Nat} (hp : Closed n p) (top : Nat) (qs : List Nat)
    (hq : ∀ c ∈ qs, c < n) :
    ∀ x ∈ qs.zip (answers {} p top n qs { low := top }).1, x.2 = true ↔ Captures p [] x.1 :=
  answers_exact p top n qs _ (fun _ _ h => by cases h) (answers_cuts hp qs _ hq)

end GoroutineCtx.Closure
