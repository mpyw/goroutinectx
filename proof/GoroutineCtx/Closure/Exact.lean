import GoroutineCtx.Closure.Model

/-!
The analyzer's answers are right: each question asked in a pass, in any order and after any
others, is answered with whether the closure captures a context (`answers_exact`), unless the
bound on the work cut it short. What a pass remembers is right even after a cut
(`visit_spec`, the part on `MemoOk`).

The proof follows what a `false` answer rests on. A closure reached again on the stack is
answered `false` at once, so a `false` further in may be wrong. But it can only be wrong with an
excuse: one of the closures it was cut at captures a context, by a derivation no higher
(`Excuse`). When the only excuse left for a closure is the closure itself, a derivation of least
height leaves none, so its answer is right, and that is when it is remembered.
-/

namespace GoroutineCtx.Closure

/-! ### What holds, holds with more height and in fewer factories -/

theorem G.holds_mono {h h' : List Nat → Nat → Prop}
    (hh : ∀ m m' c, (∀ x ∈ m', x ∈ m) → h m c → h' m' c) (g : G) :
    ∀ {m m' : List Nat}, (∀ x ∈ m', x ∈ m) → g.Holds h m → g.Holds h' m' := by
  induction g with
  | leaf b => intro _ _ _ hg; exact hg
  | cut _ _ => intro _ _ _ hg; exact hg
  | param f => intro _ _ hm hg hf; exact hg (hm f hf)
  | ask c => intro m m' hm hg; exact hh m m' c hm hg
  | and a b iha ihb => intro _ _ hm hg; exact ⟨iha hm hg.1, ihb hm hg.2⟩
  | or a b iha ihb => intro _ _ hm hg; exact hg.imp (iha hm) (ihb hm)
  | within f g ih =>
    intro m m' hm hg
    refine ih (m := f :: m) (m' := f :: m') ?_ hg
    intro x hx
    cases List.mem_cons.mp hx with
    | inl e => exact e ▸ List.mem_cons_self
    | inr hx => exact List.mem_cons_of_mem _ (hm x hx)

theorem Item.holds_mono {h h' : List Nat → Nat → Prop}
    (hh : ∀ m m' c, (∀ x ∈ m', x ∈ m) → h m c → h' m' c) (i : Item)
    {m m' : List Nat} (hm : ∀ x ∈ m', x ∈ m) (hi : i.Holds h m) : i.Holds h' m' := by
  cases i with
  | share c => exact hh m m' c hm hi
  | judge g => exact g.holds_mono hh hm hi

theorem holdsIn_mono {p : Prog} : ∀ {n k : Nat} {m m' : List Nat} {c : Nat}, n ≤ k →
    (∀ x ∈ m', x ∈ m) → HoldsIn p n m c → HoldsIn p k m' c
  | 0, _, _, _, _, _, _, h => h.elim
  | n + 1, 0, _, _, _, hk, _, _ => absurd hk (by omega)
  | n + 1, k + 1, _, _, _, hk, hm, ⟨i, hi, h⟩ =>
    ⟨i, hi, i.holds_mono (h' := HoldsIn p k) (fun _ _ _ hm h => holdsIn_mono (by omega) hm h) hm h⟩

theorem holdsIn_height {p : Prog} {n k : Nat} {m : List Nat} {c : Nat} (hk : n ≤ k)
    (h : HoldsIn p n m c) : HoldsIn p k m c := holdsIn_mono hk (fun _ h => h) h

/-- A judgement asks finitely many questions, so one height is enough for all. -/
theorem G.holds_finite {p : Prog} (g : G) :
    ∀ {m : List Nat}, g.Holds (Captures p) m → ∃ n, g.Holds (HoldsIn p n) m := by
  have up : ∀ (g : G) {n k : Nat} {m : List Nat}, n ≤ k → g.Holds (HoldsIn p n) m →
      g.Holds (HoldsIn p k) m := fun g _ k _ hk h =>
    g.holds_mono (h' := HoldsIn p k) (fun _ _ _ hm h => holdsIn_mono hk hm h) (fun _ h => h) h
  induction g with
  | leaf b => intro _ h; exact ⟨0, h⟩
  | cut _ _ => intro _ h; exact ⟨0, h⟩
  | param f => intro _ h; exact ⟨0, h⟩
  | ask c => intro _ h; exact h
  | and a b iha ihb =>
    intro _ h
    obtain ⟨n, hn⟩ := iha h.1
    obtain ⟨k, hk⟩ := ihb h.2
    exact ⟨n + k, up a (by omega) hn, up b (by omega) hk⟩
  | or a b iha ihb =>
    intro _ h
    cases h with
    | inl h => obtain ⟨n, hn⟩ := iha h; exact ⟨n, .inl hn⟩
    | inr h => obtain ⟨n, hn⟩ := ihb h; exact ⟨n, .inr hn⟩
  | within f g ih => intro _ h; exact ih (m := f :: _) h

theorem captures_of_item {p : Prog} {m : List Nat} {c : Nat} {i : Item} (hi : i ∈ p c)
    (h : i.Holds (Captures p) m) : Captures p m c := by
  cases i with
  | share d => obtain ⟨n, hn⟩ := h; exact ⟨n + 1, _, hi, hn⟩
  | judge g => obtain ⟨n, hn⟩ := g.holds_finite h; exact ⟨n + 1, _, hi, hn⟩

/-! ### Excuses -/

/-- One of the closures in `R` captures a context by a derivation of height at most `n`. -/
def Excuse (p : Prog) (R : Nat × List Nat → Prop) (n : Nat) : Prop :=
  ∃ x, R x ∧ HoldsIn p n x.2 x.1

theorem Excuse.imp {p : Prog} {R R' : Nat × List Nat → Prop} {n k : Nat}
    (hR : ∀ x, R x → R' x) (hk : n ≤ k) : Excuse p R n → Excuse p R' k
  | ⟨x, hx, h⟩ => ⟨x, hR x hx, holdsIn_height hk h⟩

/-- `x` is on the stack at depth `low` or deeper. -/
def OnStack (low : Nat) : Stack → Nat × List Nat → Prop
  | [], _ => False
  | y :: s, x => (y = x ∧ low ≤ s.length + 1) ∨ OnStack low s x

theorem onStack_low {low low' : Nat} (h : low' ≤ low) : ∀ {s : Stack} {x : Nat × List Nat},
    OnStack low s x → OnStack low' s x
  | _ :: _, _, .inl ⟨e, hl⟩ => .inl ⟨e, by omega⟩
  | _ :: _, _, .inr hx => .inr (onStack_low h hx)

theorem onStack_mem {low : Nat} : ∀ {s : Stack} {x : Nat × List Nat}, OnStack low s x → x ∈ s
  | _ :: _, _, .inl ⟨e, _⟩ => e ▸ List.mem_cons_self
  | _ :: _, _, .inr hx => List.mem_cons_of_mem _ (onStack_mem hx)

theorem onStack_of_mem : ∀ {s : Stack} {x : Nat × List Nat}, x ∈ s → OnStack 0 s x
  | y :: s, x, h => by
    cases List.mem_cons.mp h with
    | inl e => exact .inl ⟨e.symm, by omega⟩
    | inr h => exact .inr (onStack_of_mem h)

theorem onStack_le {low : Nat} : ∀ {s : Stack} {x : Nat × List Nat}, OnStack low s x →
    low ≤ s.length
  | _ :: _, _, .inl ⟨_, h⟩ => h
  | _ :: _, _, .inr hx => by have := onStack_le hx; simp only [List.length_cons]; omega

theorem onStack_of_depthOf : ∀ {s : Stack} {c d : Nat}, depthOf s c = some d →
    ∃ m, OnStack d s (c, m)
  | y :: s, c, d, h => by
    unfold depthOf at h
    split at h
    · rename_i e
      injection h with h
      exact ⟨y.2, .inl ⟨by rw [← e], by omega⟩⟩
    · obtain ⟨m, hm⟩ := onStack_of_depthOf h
      exact ⟨m, .inr hm⟩

/-- What a `false` answer cut at `low` may be wrong about: the closures on the stack from that
depth on, and for depth 0 those seen in the question too. -/
def Esc (low : Nat) (stack : Stack) (seen m : List Nat) (x : Nat × List Nat) : Prop :=
  OnStack low stack x ∨ (low = 0 ∧ x.1 ∈ seen ∧ x.2 = m)

theorem esc_mono {low low' : Nat} {stack : Stack} {seen seen' m : List Nat} (hl : low' ≤ low)
    (hs : ∀ x ∈ seen, x ∈ seen') (x : Nat × List Nat) (h : Esc low stack seen m x) :
    Esc low' stack seen' m x := by
  cases h with
  | inl h => exact .inl (onStack_low hl h)
  | inr h => exact .inr ⟨by omega, hs _ h.2.1, h.2.2⟩

/-- Each closure seen in the question is still on the stack, or it captures a context only when
another closure on the stack or seen does, by a lower derivation. -/
def SeenInv (p : Prog) (stack : Stack) (m seen : List Nat) : Prop :=
  ∀ e ∈ seen, (e, m) ∈ stack ∨
    ∀ n, HoldsIn p (n + 1) m e → Excuse p (fun x => x ∈ stack ∨ (x.1 ∈ seen ∧ x.2 = m)) n

/-- Every verdict remembered is right. -/
def MemoOk (p : Prog) (s : St) : Prop :=
  ∀ c b, s.memo c = some b → (b = true ↔ Captures p [] c)

/-! ### What each function guarantees -/

/-- The part that needs no answer: `memo` stays right, and the rest moves one way. -/
structure Step (p : Prog) (stack : Stack) (s s' : St) : Prop where
  memo : MemoOk p s'
  cuts : s.cuts ≤ s'.cuts
  low : stack ≠ [] → s'.low ≤ s.low
  seen : ∀ x ∈ s.seen, x ∈ s'.seen

/-- `v` is right about each closure it visits with `stack` around it. -/
def VisitSpec (p : Prog) (stack : Stack) (v : Visitor) : Prop :=
  ∀ m c s, (∀ x ∈ stack, ∀ f ∈ x.2, f ∈ m) → MemoOk p s →
    Step p stack s (v m c s).2 ∧
    ((v m c s).2.cuts = s.cuts →
      ((v m c s).1 = true → Captures p m c) ∧
      ((v m c s).1 = false →
        (∀ n, HoldsIn p n m c → Excuse p (Esc (v m c s).2.low stack (v m c s).2.seen m) n) ∧
        (SeenInv p stack m s.seen → SeenInv p stack m (v m c s).2.seen)))

/-- The same for a judgement, which leaves what the question has seen as it was, and so never
rests on it. -/
def JudgeSpec (p : Prog) (stack : Stack) (P : (List Nat → Nat → Prop) → Prop)
    (s : St) (r : Bool × St) : Prop :=
  Step p stack s r.2 ∧ r.2.seen = s.seen ∧
  (r.2.cuts = s.cuts →
    (r.1 = true → P (Captures p)) ∧
    (r.1 = false → ∀ n, P (HoldsIn p n) → Excuse p (fun x => OnStack r.2.low stack x) n))

theorem ask_spec {p : Prog} {stack : Stack} {v : Visitor} (hv : VisitSpec p stack v)
    (m : List Nat) (c : Nat) (s : St) (hm : ∀ x ∈ stack, ∀ f ∈ x.2, f ∈ m) (hs : MemoOk p s) :
    JudgeSpec p stack (fun h => h m c) s (ask v m c s) := by
  obtain ⟨st, ans⟩ := hv m c { s with seen := [] } hm hs
  refine ⟨⟨st.memo, st.cuts, st.low, fun x h => h⟩, rfl, fun hc => ?_⟩
  obtain ⟨t, f⟩ := ans hc
  refine ⟨t, fun hb n h => ?_⟩
  obtain ⟨ex, inv⟩ := f hb
  have inv := inv (by intro e he; cases he)
  -- An excuse among those seen in the question has a lower one, and so on.
  have down : ∀ n e, e ∈ (v m c { s with seen := [] }).2.seen → HoldsIn p n m e →
      Excuse p (fun x => OnStack 0 stack x) n := by
    intro n
    induction n with
    | zero => intro e _ h; exact h.elim
    | succ n ih =>
      intro e he h
      cases inv e he with
      | inl on => exact ⟨(e, m), onStack_of_mem on, h⟩
      | inr low =>
        obtain ⟨x, hx, hxn⟩ := low n h
        cases hx with
        | inl on => exact ⟨x, onStack_of_mem on, holdsIn_height (by omega) hxn⟩
        | inr hx =>
          refine (ih x.1 hx.1 ?_).imp (fun _ h => h) (by omega)
          rw [← hx.2]
          exact hxn
  obtain ⟨x, hx, hxn⟩ := ex n h
  cases hx with
  | inl on => exact ⟨x, on, hxn⟩
  | inr hx =>
    have l : (ask v m c s).2.low = 0 := hx.1
    rw [l]
    refine down n x.1 hx.2.1 ?_
    rw [← hx.2.2]
    exact hxn

theorem evalG_spec {p : Prog} {stack : Stack} {v : Visitor} (hv : VisitSpec p stack v)
    (hne : stack ≠ []) (g : G) : ∀ (m : List Nat) (s : St),
    (∀ x ∈ stack, ∀ f ∈ x.2, f ∈ m) → MemoOk p s →
    JudgeSpec p stack (fun h => g.Holds h m) s (evalG v m g s) := by
  have refl : ∀ s, MemoOk p s → Step p stack s s := fun s hs =>
    ⟨hs, Nat.le_refl _, fun _ => Nat.le_refl _, fun _ h => h⟩
  induction g with
  | leaf b =>
    intro m s _ hs
    refine ⟨refl s hs, rfl, fun _ => ⟨fun h => h, fun h n hn => ?_⟩⟩
    simp only [evalG] at h
    simp only [G.Holds] at hn
    rw [h] at hn
    cases hn
  | cut got want =>
    intro m s _ hs
    refine ⟨⟨hs, by simp only [evalG]; omega, fun _ => Nat.le_refl _, fun _ h => h⟩, rfl, ?_⟩
    intro hc
    simp only [evalG] at hc
    omega
  | param f =>
    intro m s _ hs
    refine ⟨refl s hs, rfl, fun _ => ⟨fun h => ?_, fun h n hn => ?_⟩⟩
    · simpa [evalG, G.Holds] using h
    · have : f ∈ m := by simpa [evalG] using h
      exact absurd this hn
  | ask c =>
    intro m s hm hs
    exact ask_spec hv m c s hm hs
  | and a b iha ihb =>
    intro m s hm hs
    obtain ⟨sa, ea, ra⟩ := iha m s hm hs
    simp only [evalG]
    by_cases h : (evalG v m a s).1 = true
    · rw [ite_eq_left h]
      obtain ⟨sb, eb, rb⟩ := ihb m _ hm sa.memo
      refine ⟨⟨sb.memo, Nat.le_trans sa.cuts sb.cuts,
        fun hn => Nat.le_trans (sb.low hn) (sa.low hn), fun x hx => sb.seen x (sa.seen x hx)⟩,
        eb.trans ea, fun hc => ?_⟩
      have c1 := sa.cuts
      have c2 := sb.cuts
      obtain ⟨tb, fb⟩ := rb (by omega)
      obtain ⟨ta, _⟩ := ra (by omega)
      exact ⟨fun hb => ⟨ta h, tb hb⟩, fun hb n hn => fb hb n hn.2⟩
    · rw [ite_eq_right h]
      refine ⟨sa, ea, fun hc => ?_⟩
      obtain ⟨_, fa⟩ := ra hc
      exact ⟨fun hb => absurd hb h, fun hb n hn => fa hb n hn.1⟩
  | or a b iha ihb =>
    intro m s hm hs
    obtain ⟨sa, ea, ra⟩ := iha m s hm hs
    simp only [evalG]
    by_cases h : (evalG v m a s).1 = true
    · rw [ite_eq_left h]
      refine ⟨sa, ea, fun hc => ?_⟩
      obtain ⟨ta, _⟩ := ra hc
      exact ⟨fun hb => .inl (ta hb), fun hb => by rw [h] at hb; cases hb⟩
    · rw [ite_eq_right h]
      obtain ⟨sb, eb, rb⟩ := ihb m _ hm sa.memo
      refine ⟨⟨sb.memo, Nat.le_trans sa.cuts sb.cuts,
        fun hn => Nat.le_trans (sb.low hn) (sa.low hn), fun x hx => sb.seen x (sa.seen x hx)⟩,
        eb.trans ea, fun hc => ?_⟩
      have c1 := sa.cuts
      have c2 := sb.cuts
      obtain ⟨tb, fb⟩ := rb (by omega)
      obtain ⟨_, fa⟩ := ra (by omega)
      refine ⟨fun hb => .inr (tb hb), fun hb n hn => ?_⟩
      cases hn with
      | inl hn =>
        exact (fa (by simpa using h) n hn).imp (fun x hx => onStack_low (sb.low hne) hx)
          (Nat.le_refl _)
      | inr hn => exact fb hb n hn
  | within f g ih =>
    intro m s hm hs
    exact ih (f :: m) s (fun x hx k hk => List.mem_cons_of_mem _ (hm x hx k hk)) hs

/-- `evalItems` is right about the items `is` of a closure. -/
def ItemsSpec (p : Prog) (stack : Stack) (m : List Nat) (is : List Item) (s : St)
    (r : Bool × St) : Prop :=
  Step p stack s r.2 ∧
  (r.2.cuts = s.cuts →
    (r.1 = true → ∃ i ∈ is, i.Holds (Captures p) m) ∧
    (r.1 = false →
      (∀ n, ∀ i ∈ is, i.Holds (HoldsIn p n) m → Excuse p (Esc r.2.low stack r.2.seen m) n) ∧
      (SeenInv p stack m s.seen → SeenInv p stack m r.2.seen)))

theorem evalItem_spec {p : Prog} {stack : Stack} {v : Visitor} (hv : VisitSpec p stack v)
    (hne : stack ≠ []) (m : List Nat) (i : Item) (s : St)
    (hm : ∀ x ∈ stack, ∀ f ∈ x.2, f ∈ m) (hs : MemoOk p s) :
    ItemsSpec p stack m [i] s (evalItem v m i s) := by
  cases i with
  | share c =>
    obtain ⟨st, ans⟩ := hv m c s hm hs
    refine ⟨st, fun hc => ?_⟩
    obtain ⟨t, f⟩ := ans hc
    refine ⟨fun hb => ⟨_, List.mem_singleton.mpr rfl, t hb⟩, fun hb => ⟨?_, (f hb).2⟩⟩
    intro n i hi h
    rw [List.mem_singleton.mp hi] at h
    exact (f hb).1 n h
  | judge g =>
    obtain ⟨st, se, ans⟩ := evalG_spec hv hne g m s hm hs
    refine ⟨st, fun hc => ?_⟩
    obtain ⟨t, f⟩ := ans hc
    refine ⟨fun hb => ⟨_, List.mem_singleton.mpr rfl, t hb⟩, fun hb => ⟨?_, ?_⟩⟩
    · intro n i hi h
      rw [List.mem_singleton.mp hi] at h
      exact (f hb n h).imp (fun _ h => .inl h) (Nat.le_refl _)
    · intro inv
      simp only [evalItem]
      rw [se]
      exact inv

theorem evalItems_spec {p : Prog} {stack : Stack} {v : Visitor} (hv : VisitSpec p stack v)
    (hne : stack ≠ []) (m : List Nat) (hm : ∀ x ∈ stack, ∀ f ∈ x.2, f ∈ m) :
    ∀ (is : List Item) (s : St), MemoOk p s → ItemsSpec p stack m is s (evalItems v m is s)
  | [], s, hs =>
    ⟨⟨hs, Nat.le_refl _, fun _ => Nat.le_refl _, fun _ h => h⟩, fun _ =>
      ⟨fun h => (by cases h), fun _ => ⟨fun _ _ hi => (by cases hi), fun h => h⟩⟩⟩
  | i :: is, s, hs => by
    obtain ⟨s1, r1⟩ := evalItem_spec hv hne m i s hm hs
    simp only [evalItems]
    by_cases h : (evalItem v m i s).1 = true
    · rw [ite_eq_left h]
      refine ⟨s1, fun hc => ⟨fun hb => ?_, fun hb => by rw [h] at hb; cases hb⟩⟩
      obtain ⟨j, hj, hh⟩ := (r1 hc).1 hb
      rw [List.mem_singleton.mp hj] at hh
      exact ⟨i, List.mem_cons_self, hh⟩
    · rw [ite_eq_right h]
      obtain ⟨s2, r2⟩ := evalItems_spec hv hne m hm is _ s1.memo
      refine ⟨⟨s2.memo, Nat.le_trans s1.cuts s2.cuts,
        fun hn => Nat.le_trans (s2.low hn) (s1.low hn), fun x hx => s2.seen x (s1.seen x hx)⟩,
        fun hc => ?_⟩
      have c1 := s1.cuts
      have c2 := s2.cuts
      obtain ⟨t2, f2⟩ := r2 (by omega)
      obtain ⟨_, f1⟩ := r1 (by omega)
      have f1 := f1 (by simpa using h)
      refine ⟨fun hb => ?_, fun hb => ⟨?_, fun inv => (f2 hb).2 (f1.2 inv)⟩⟩
      · obtain ⟨j, hj, hh⟩ := t2 hb
        exact ⟨j, List.mem_cons_of_mem _ hj, hh⟩
      · intro n j hj hh
        cases List.mem_cons.mp hj with
        | inl e =>
          exact (f1.1 n i List.mem_cons_self (e ▸ hh)).imp
            (esc_mono (s2.low hne) s2.seen) (Nat.le_refl _)
        | inr hj => exact (f2 hb).1 n j hj hh

/-! ### One closure -/

theorem known_spec {p : Prog} {stack : Stack} {m : List Nat} {c : Nat} {s : St} {r : Bool × St}
    (hm : ∀ x ∈ stack, ∀ f ∈ x.2, f ∈ m) (hs : MemoOk p s)
    (h : known {} stack m c s = some r) :
    Step p stack s r.2 ∧ r.2.seen = s.seen ∧
    (r.1 = true → Captures p m c) ∧
    (r.1 = false → ∀ n, HoldsIn p n m c → Excuse p (Esc r.2.low stack r.2.seen m) n) := by
  have fresh : ∀ {b}, m = [] → s.memo c = some b → (b = true ↔ Captures p m c) := by
    intro b e hb
    rw [e]
    exact hs c b hb
  unfold known at h
  simp only [Bool.not_true, Bool.false_or, List.isEmpty_iff] at h
  split at h
  · rename_i d hd
    injection h with h
    subst h
    refine ⟨⟨hs, Nat.le_refl _, fun _ => Nat.min_le_left _ _, fun _ h => h⟩, rfl,
      fun h => (by cases h), fun _ n hn => ?_⟩
    obtain ⟨mx, on⟩ := onStack_of_depthOf hd
    refine ⟨(c, mx), .inl (onStack_low (Nat.min_le_right _ _) on), ?_⟩
    exact holdsIn_mono (Nat.le_refl _) (hm _ (onStack_mem on)) hn
  · split at h
    · rename_i hc
      split at h
      · rename_i hf
        injection h with h
        subst h
        refine ⟨⟨hs, Nat.le_refl _, fun _ => Nat.le_refl _, fun _ h => h⟩, rfl,
          fun h => (by cases h), fun _ n hn => ?_⟩
        have hf : s.memo c = some false ∧ m = [] := by simpa using hf
        have := (fresh hf.2 hf.1).mpr ⟨n, hn⟩
        cases this
      · injection h with h
        subst h
        exact ⟨⟨hs, Nat.le_refl _, fun _ => Nat.zero_le _, fun _ h => h⟩, rfl,
          fun h => (by cases h), fun _ n hn => ⟨(c, m), .inr ⟨rfl, hc, rfl⟩, hn⟩⟩
    · split at h
      · rename_i hf
        have hf : m = [] := by simpa using hf
        cases hb : s.memo c with
        | none => rw [hb] at h; cases h
        | some b =>
          rw [hb] at h
          injection h with h
          subst h
          refine ⟨⟨hs, Nat.le_refl _, fun _ => Nat.le_refl _, fun _ h => h⟩, rfl,
            (fresh hf hb).mp, fun h n hn => ?_⟩
          have := (fresh hf hb).mpr ⟨n, hn⟩
          have h : b = false := h
          rw [h] at this
          cases this
      · cases h

/-- What the items of `c` leave, once `c` is off the stack. -/
theorem finish_spec {p : Prog} {top : Nat} {stack : Stack} {m : List Nat} {c : Nat} {s : St}
    {r : Bool × St}
    (h : ItemsSpec p ((c, m) :: stack) m (p c) { s with seen := c :: s.seen, low := top } r) :
    Step p stack s (finish {} top stack m c s r).2 ∧
    ((finish {} top stack m c s r).2.cuts = s.cuts →
      ((finish {} top stack m c s r).1 = true → Captures p m c) ∧
      ((finish {} top stack m c s r).1 = false →
        (∀ n, HoldsIn p n m c → Excuse p (Esc (finish {} top stack m c s r).2.low stack
          (finish {} top stack m c s r).2.seen m) n) ∧
        (SeenInv p stack m s.seen →
          SeenInv p stack m (finish {} top stack m c s r).2.seen))) := by
  obtain ⟨st, ans⟩ := h
  have hcuts : (finish {} top stack m c s r).2.cuts = r.2.cuts := by
    unfold finish; split <;> rfl
  have hseen : (finish {} top stack m c s r).2.seen = r.2.seen := by
    unfold finish; split <;> rfl
  have hfst : (finish {} top stack m c s r).1 = r.1 := by
    unfold finish; split <;> rfl
  have hlow : stack ≠ [] → (finish {} top stack m c s r).2.low ≤ s.low := by
    intro hne
    have he : stack.isEmpty = false := by
      cases stack with
      | nil => exact absurd rfl hne
      | cons _ _ => rfl
    unfold finish
    simp only [outerLow, he]
    split
    · exact Nat.le_refl _
    · exact Nat.min_le_left _ _
  have sub : ∀ x ∈ s.seen, x ∈ r.2.seen := fun x hx => st.seen x (List.mem_cons_of_mem _ hx)
  have cIn : c ∈ r.2.seen := st.seen c List.mem_cons_self
  have t : r.2.cuts = s.cuts → r.1 = true → Captures p m c := fun hc hb => by
    obtain ⟨i, hi, hh⟩ := (ans hc).1 hb
    exact captures_of_item hi hh
  -- An excuse for `c` itself is at a lower height, so another one is left in the end.
  have f : r.2.cuts = s.cuts → r.1 = false → ∀ n, HoldsIn p n m c →
      Excuse p (Esc r.2.low stack r.2.seen m) n := by
    intro hc hb n
    induction n with
    | zero => intro h; exact h.elim
    | succ n ih =>
      intro ⟨i, hi, hh⟩
      obtain ⟨x, hx, hxn⟩ := ((ans hc).2 hb).1 n i hi hh
      cases hx with
      | inl on =>
        cases on with
        | inl e =>
          have e : (c, m) = x := e.1
          subst e
          exact (ih hxn).imp (fun _ h => h) (by omega)
        | inr on => exact ⟨x, .inl on, holdsIn_height (by omega) hxn⟩
      | inr hx => exact ⟨x, .inr hx, holdsIn_height (by omega) hxn⟩
  have exact_of : stack.length + 1 ≤ r.2.low → r.2.cuts = s.cuts →
      (r.1 = true ↔ Captures p m c) := by
    intro hl hc
    refine ⟨t hc, fun ⟨n, hn⟩ => ?_⟩
    cases hb : r.1 with
    | true => rfl
    | false =>
      obtain ⟨x, hx, _⟩ := f hc hb n hn
      cases hx with
      | inl on => have := onStack_le on; omega
      | inr hx => have := hx.1; omega
  refine ⟨⟨?_, ?_, hlow, ?_⟩, ?_⟩
  · intro x b hx
    unfold finish at hx
    split at hx
    · rename_i hl
      have hl : stack.length + 1 ≤ r.2.low := by simpa using hl
      dsimp only at hx
      split at hx
      · rename_i hw
        have hw : m = [] ∧ r.2.cuts = s.cuts := by simpa using hw
        dsimp only at hx
        split at hx
        · rename_i e
          injection hx with hx
          subst hx
          subst e
          have := exact_of hl hw.2
          rw [hw.1] at this
          exact this
        · exact st.memo x b hx
      · exact st.memo x b hx
    · exact st.memo x b hx
  · rw [hcuts]; exact st.cuts
  · rw [hseen]; exact sub
  · rw [hcuts, hfst, hseen]
    intro hc
    refine ⟨t hc, fun hb => ⟨fun n hn => ?_, fun inv => ?_⟩⟩
    · obtain ⟨x, hx, hxn⟩ := f hc hb n hn
      refine ⟨x, ?_, hxn⟩
      unfold finish
      split
      · rename_i hl
        have hl : stack.length + 1 ≤ r.2.low := by simpa using hl
        cases hx with
        | inl on => have := onStack_le on; omega
        | inr hx => have := hx.1; omega
      · exact esc_mono (Nat.min_le_right _ _) (fun _ h => h) x hx
    · -- `c` is seen now, and no longer on the stack.
      have inv' : SeenInv p ((c, m) :: stack) m (c :: s.seen) := by
        intro e he
        cases List.mem_cons.mp he with
        | inl e' => rw [e']; exact .inl List.mem_cons_self
        | inr he =>
          cases inv e he with
          | inl on => exact .inl (List.mem_cons_of_mem _ on)
          | inr h =>
            refine .inr fun n hn => (h n hn).imp (fun x hx => ?_) (Nat.le_refl _)
            cases hx with
            | inl on => exact .inl (List.mem_cons_of_mem _ on)
            | inr hx => exact .inr ⟨List.mem_cons_of_mem _ hx.1, hx.2⟩
      have after := ((ans hc).2 hb).2 inv'
      have off : ∀ x : Nat × List Nat, x ∈ (c, m) :: stack ∨ (x.1 ∈ r.2.seen ∧ x.2 = m) →
          x ∈ stack ∨ (x.1 ∈ r.2.seen ∧ x.2 = m) := by
        intro x hx
        cases hx with
        | inl on =>
          cases List.mem_cons.mp on with
          | inl e => rw [e]; exact .inr ⟨cIn, rfl⟩
          | inr on => exact .inl on
        | inr hx => exact .inr hx
      intro e he
      by_cases ec : e = c
      · subst ec
        refine .inr fun n hn => ?_
        obtain ⟨i, hi, hh⟩ := hn
        refine (((ans hc).2 hb).1 n i hi hh).imp (fun x hx => off x ?_) (Nat.le_refl _)
        cases hx with
        | inl on => exact .inl (onStack_mem on)
        | inr hx => exact .inr hx.2
      · cases after e he with
        | inl on =>
          cases List.mem_cons.mp on with
          | inl e' => exact absurd (congrArg Prod.fst e') ec
          | inr on => exact .inl on
        | inr h => exact .inr fun n hn => (h n hn).imp off (Nat.le_refl _)

theorem visit_spec (p : Prog) (top : Nat) : ∀ (fuel : Nat) (stack : Stack),
    VisitSpec p stack (visit {} p top fuel stack)
  | fuel, stack, m, c, s, hm, hs => by
    cases hk : known {} stack m c s with
    | some r =>
      have e : visit {} p top fuel stack m c s = r := by
        cases fuel <;> (unfold visit; rw [hk])
      rw [e]
      obtain ⟨st, se, t, f⟩ := known_spec hm hs hk
      exact ⟨st, fun _ => ⟨t, fun hb => ⟨f hb, fun inv => se.symm ▸ inv⟩⟩⟩
    | none =>
      cases fuel with
      | zero =>
        have e : visit {} p top 0 stack m c s = (false, { s with cuts := s.cuts + 1 }) := by
          unfold visit; rw [hk]
        rw [e]
        refine ⟨⟨hs, by dsimp only; omega, fun _ => Nat.le_refl _, fun _ h => h⟩, fun hc => ?_⟩
        dsimp only at hc
        omega
      | succ fuel =>
        have e : visit {} p top (fuel + 1) stack m c s =
            finish {} top stack m c s
              (evalItems (visit {} p top fuel ((c, m) :: stack)) m (p c)
                { s with seen := c :: s.seen, low := top }) := by
          conv => lhs; unfold visit
          rw [hk]
        rw [e]
        refine finish_spec (evalItems_spec (visit_spec p top fuel _) (by simp) m ?_ _ _ hs)
        intro x hx f hf
        cases List.mem_cons.mp hx with
        | inl e => rw [e] at hf; exact hf
        | inr hx => exact hm x hx f hf

/-! ### Every question -/

/-- An answer no bound cut short is whether the closure captures a context. -/
theorem ask_exact {p : Prog} {top fuel : Nat} {m : List Nat} {c : Nat} {s : St}
    (hs : MemoOk p s) (hc : (ask (visit {} p top fuel []) m c s).2.cuts = s.cuts) :
    (ask (visit {} p top fuel []) m c s).1 = true ↔ Captures p m c := by
  obtain ⟨_, _, ans⟩ := ask_spec (visit_spec p top fuel []) m c s (fun _ h => by cases h) hs
  obtain ⟨t, f⟩ := ans hc
  refine ⟨t, fun ⟨n, hn⟩ => ?_⟩
  cases hb : (ask (visit {} p top fuel []) m c s).1 with
  | true => rfl
  | false =>
    obtain ⟨_, on, _⟩ := f hb n hn
    exact on.elim

theorem answers_cuts_le (p : Prog) (top fuel : Nat) : ∀ (qs : List Nat) (s : St), MemoOk p s →
    s.cuts ≤ (answers {} p top fuel qs s).2.cuts
  | [], _, _ => Nat.le_refl _
  | c :: qs, s, hs => by
    obtain ⟨st, _, _⟩ := ask_spec (visit_spec p top fuel []) [] c s (fun _ h => by cases h) hs
    exact Nat.le_trans st.cuts (answers_cuts_le p top fuel qs _ st.memo)

theorem answers_length (rule : Rule) (p : Prog) (top fuel : Nat) : ∀ (qs : List Nat) (s : St),
    (answers rule p top fuel qs s).1.length = qs.length
  | [], _ => rfl
  | c :: qs, s => by
    simp only [answers, List.length_cons]
    rw [answers_length rule p top fuel qs]

/-- The answers of a pass, whatever was asked before each. -/
theorem answers_exact (p : Prog) (top fuel : Nat) : ∀ (qs : List Nat) (s : St), MemoOk p s →
    (answers {} p top fuel qs s).2.cuts = s.cuts →
    ∀ x ∈ qs.zip (answers {} p top fuel qs s).1, x.2 = true ↔ Captures p [] x.1
  | [], _, _, _ => fun _ h => by cases h
  | c :: qs, s, hs, hc => by
    obtain ⟨st, _, _⟩ := ask_spec (visit_spec p top fuel []) [] c s (fun _ h => by cases h) hs
    have h1 := st.cuts
    have h2 := answers_cuts_le p top fuel qs _ st.memo
    have hc' : (answers {} p top fuel qs (ask (visit {} p top fuel []) [] c s).2).2.cuts =
        s.cuts := hc
    intro x hx
    simp only [answers, List.zip_cons_cons] at hx
    cases List.mem_cons.mp hx with
    | inl e => rw [e]; exact ask_exact hs (by omega)
    | inr hx => exact answers_exact p top fuel qs _ st.memo (by omega) x hx

end GoroutineCtx.Closure
