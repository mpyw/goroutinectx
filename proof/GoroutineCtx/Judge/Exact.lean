import GoroutineCtx.Closure.Fuel
import GoroutineCtx.Judge.Model

/-!
The analyzer's verdict is right (`judge_right`): it ends, a verdict that is not a pass has a
reason, and a pass has none. So the order of the sources, and of what a factory is given and
returns, never matters (`judge_reorder`).

A verdict is never too bad, in any round: a bound is one that an earlier round found
(`Inv.up`). It can be too good, when it rests on the bound of a value still being judged. When
the round is not stale, no bound taken was better than the verdict found, so the verdicts of the
round agree with the formulas, and a derivation of any height shows in them (`below_judged`).
-/

namespace GoroutineCtx.Judge

theorem G.below_mono {h h' : Nat → Prop} {t : Nat} (hh : ∀ k, h k → h' k) :
    ∀ {g : G}, g.Below h t → g.Below h' t
  | .leaf _, H => H
  | .node k, H => hh k H
  | .all _ _, H => H.imp (below_mono hh) (below_mono hh)
  | .any _ _, H => ⟨below_mono hh H.1, below_mono hh H.2⟩

theorem belowIn_mono {p : Prog} {t : Nat} : ∀ {n m k : Nat}, n ≤ m → BelowIn p t n k → BelowIn p t m k
  | 0, _, _, _, h => h.elim
  | n + 1, 0, _, hm, _ => absurd hm (by omega)
  | n + 1, m + 1, _, hm, h => G.below_mono (fun _ h => belowIn_mono (by omega) h) h

theorem G.below_finite {p : Prog} {t : Nat} : ∀ {g : G}, g.Below (Bad p t) t →
    ∃ n, g.Below (BelowIn p t n) t
  | .leaf _, h => ⟨0, h⟩
  | .node _, h => h
  | .all _ _, h => by
    cases h with
    | inl h => obtain ⟨n, h⟩ := below_finite h; exact ⟨n, .inl h⟩
    | inr h => obtain ⟨n, h⟩ := below_finite h; exact ⟨n, .inr h⟩
  | .any _ _, h => by
    obtain ⟨n, ha⟩ := below_finite h.1
    obtain ⟨m, hb⟩ := below_finite h.2
    exact ⟨n + m, below_mono (fun _ h => belowIn_mono (by omega) h) ha,
      below_mono (fun _ h => belowIn_mono (by omega) h) hb⟩

theorem bad_of_below {p : Prog} {t k : Nat} (h : (p k).Below (Bad p t) t) : Bad p t k := by
  obtain ⟨n, h⟩ := G.below_finite h
  exact ⟨n + 1, h⟩

/-! ### What a verdict rests on -/

/-- A verdict of `x` that something judged in the round may rest on. `B` holds the bounds the
round began with. -/
def Val (B : Nat → Nat) (s : St) (x v : Nat) : Prop :=
  s.judged x = some v ∨ (s.taken x = true ∧ v = B x)

/-- `r` agrees with `g`, by the verdicts it rests on. -/
def Agrees (B : Nat → Nat) (s : St) (g : G) (r : Nat) : Prop :=
  ∀ t (h : Nat → Prop), 0 < t → (∀ x, h x → ∀ v, Val B s x v → v < t) → g.Below h t → r < t

/-- `r` is not worse than the verdict of `g`. -/
def Up (p : Prog) (g : G) (r : Nat) : Prop := ∀ t, t ≤ 2 → r < t → g.Below (Bad p t) t

/-- `s'` knows what `s` does. -/
structure Ext (s s' : St) : Prop where
  judged : ∀ x v, s.judged x = some v → s'.judged x = some v
  taken : ∀ x, s.taken x = true → s'.taken x = true
  out : s'.out = s.out

theorem Ext.refl (s : St) : Ext s s := ⟨fun _ _ h => h, fun _ h => h, rfl⟩

theorem Ext.trans {a b c : St} (h : Ext a b) (h' : Ext b c) : Ext a c :=
  ⟨fun x v e => h'.judged x v (h.judged x v e), fun x e => h'.taken x (h.taken x e),
    h'.out.trans h.out⟩

theorem Agrees.ext {B : Nat → Nat} {s s' : St} {g : G} {r : Nat} (h : Agrees B s g r)
    (e : Ext s s') : Agrees B s' g r := fun t H ht hH hg =>
  h t H ht (fun x hx v hv => hH x hx v (hv.imp (e.judged x v) (fun a => ⟨e.taken x a.1, a.2⟩))) hg

/-- What holds at any point of a round over the values below `n`. -/
structure Inv (p : Prog) (n : Nat) (B : Nat → Nat) (stack : List Nat) (s : St) : Prop where
  agrees : ∀ k v, s.judged k = some v → Agrees B s (p k) v
  taken : ∀ x, s.taken x = true → x ∈ stack ∨ ∃ v, s.judged x = some v ∧ (s.stale = true ∨ B x ≤ v)
  same : ∀ x, s.judged x = none → s.bounds x = B x
  stack : ∀ x ∈ stack, s.judged x = none
  up : ∀ x v, s.judged x = some v → v ≤ 2 ∧ ∀ t, t ≤ 2 → v < t → Bad p t x
  bounds : ∀ x, s.bounds x ≤ 2 ∧ ∀ t, t ≤ 2 → s.bounds x < t → Bad p t x
  less : ∀ x, s.bounds x ≤ B x
  stale : s.stale = true → ∃ x, x < n ∧ s.bounds x < B x

/-- What judging `g` from `s` gives. -/
structure Spec (p : Prog) (n : Nat) (B : Nat → Nat) (stack : List Nat) (g : G) (s : St)
    (r : Nat × St) : Prop where
  ext : Ext s r.2
  inv : Inv p n B stack r.2
  le : r.1 ≤ 2
  agrees : Agrees B r.2 g r.1
  up : Up p g r.1

/-- `g` is made from values below `n`. -/
def G.Within (n : Nat) : G → Prop
  | .leaf _ => True
  | .node k => k < n
  | .all a b => a.Within n ∧ b.Within n
  | .any a b => a.Within n ∧ b.Within n

def Closed (n : Nat) (p : Prog) : Prop := ∀ k, k < n → (p k).Within n

theorem eval_spec {p : Prog} {n : Nat} {B : Nat → Nat} {stack : List Nat} {v : Visitor}
    (hv : ∀ k s, k < n → Inv p n B stack s → Spec p n B stack (.node k) s (v k s)) :
    ∀ (g : G) (s : St), g.Within n → Inv p n B stack s → Spec p n B stack g s (eval v g s)
  | .leaf r, s, _, hs => by
    refine ⟨Ext.refl s, hs, Nat.min_le_right _ _, ?_, ?_⟩
    · intro t _ _ _ h
      have h : r < t := h
      simp only [eval]; omega
    · intro t ht h
      simp only [eval] at h
      show r < t
      omega
  | .node k, s, hk, hs => hv k s hk hs
  | .all a b, s, hw, hs => by
    have ha := eval_spec hv a s hw.1 hs
    simp only [eval]
    split
    · rename_i h0
      refine ⟨ha.ext, ha.inv, ha.le, ?_, fun t ht h => .inl (ha.up t ht h)⟩
      intro t _ ht _ _
      omega
    · have hb := eval_spec hv b _ hw.2 ha.inv
      refine ⟨ha.ext.trans hb.ext, hb.inv, ?_, ?_, ?_⟩
      · have := ha.le
        dsimp only; omega
      · intro t H ht hH hg
        dsimp only at hH ⊢
        cases hg with
        | inl hg => have := ha.agrees.ext hb.ext t H ht hH hg; omega
        | inr hg => have := hb.agrees t H ht hH hg; omega
      · intro t ht h
        dsimp only at h
        by_cases h1 : (eval v a s).1 < t
        · exact .inl (ha.up t ht h1)
        · exact .inr (hb.up t ht (by omega))
  | .any a b, s, hw, hs => by
    have ha := eval_spec hv a s hw.1 hs
    simp only [eval]
    split
    · rename_i h2
      refine ⟨ha.ext, ha.inv, ha.le, fun t H ht hH hg => ha.agrees t H ht hH hg.1, ?_⟩
      intro t ht h
      omega
    · have hb := eval_spec hv b _ hw.2 ha.inv
      refine ⟨ha.ext.trans hb.ext, hb.inv, ?_, ?_, ?_⟩
      · have := ha.le
        have := hb.le
        dsimp only; omega
      · intro t H ht hH hg
        dsimp only at hH ⊢
        have := ha.agrees.ext hb.ext t H ht hH hg.1
        have := hb.agrees t H ht hH hg.2
        omega
      · intro t ht h
        dsimp only at h
        exact ⟨ha.up t ht (by omega), hb.up t ht (by omega)⟩

theorem finish_spec {p : Prog} {n : Nat} {B : Nat → Nat} {stack : List Nat} {k : Nat} {s : St}
    {r : Nat × St} (hk : k < n) (off : k ∉ stack) (h : Spec p n B (k :: stack) (p k) s r) :
    Spec p n B stack (.node k) s (finish k r) := by
  have new : r.2.judged k = none := h.inv.stack k List.mem_cons_self
  have hB : r.2.bounds k = B k := h.inv.same k new
  have bad : ∀ t, t ≤ 2 → r.1 < t → Bad p t k := fun t ht hr => bad_of_below (h.up t ht hr)
  have at_k : (finish k r).2.judged k = some r.1 := by simp [finish, set]
  have off_k : ∀ x, x ≠ k → (finish k r).2.judged x = r.2.judged x := by
    intro x hx; simp [finish, set, hx]
  have e : Ext r.2 (finish k r).2 := by
    refine ⟨fun x v hx => ?_, fun _ h => h, rfl⟩
    have : x ≠ k := fun e => by rw [e, new] at hx; cases hx
    rw [off_k x this]; exact hx
  have bk : (finish k r).2.bounds k = if r.1 < B k then r.1 else B k := by
    simp only [finish, hB]
    split
    · simp [set]
    · exact hB
  have bx : ∀ x, x ≠ k → (finish k r).2.bounds x = r.2.bounds x := by
    intro x hx
    simp only [finish]
    split
    · simp [set, hx]
    · rfl
  have st : (finish k r).2.stale = (r.2.stale || (decide (r.1 < B k) && r.2.taken k)) := by
    simp only [finish, hB]
  refine ⟨h.ext.trans e, ⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩, h.le, ?_, bad⟩
  · intro x v hx
    by_cases hxk : x = k
    · subst hxk
      rw [at_k] at hx
      injection hx with hx
      exact hx ▸ h.agrees.ext e
    · rw [off_k x hxk] at hx
      exact (h.inv.agrees x v hx).ext e
  · intro x hx
    have hx : r.2.taken x = true := hx
    by_cases hxk : x = k
    · subst hxk
      refine .inr ⟨r.1, at_k, ?_⟩
      by_cases hr : r.1 < B x
      · left; rw [st]; simp only [show r.2.taken x = true from hx]; simp [hr]
      · right; omega
    · cases h.inv.taken x hx with
      | inl hm =>
        cases List.mem_cons.mp hm with
        | inl e => exact absurd e hxk
        | inr hm => exact .inl hm
      | inr hm =>
        obtain ⟨v, hv, hs⟩ := hm
        refine .inr ⟨v, by rw [off_k x hxk]; exact hv, hs.imp (fun hs => ?_) id⟩
        rw [st, hs]; rfl
  · intro x hx
    have hxk : x ≠ k := fun e => by rw [e, at_k] at hx; cases hx
    rw [off_k x hxk] at hx
    rw [bx x hxk]; exact h.inv.same x hx
  · intro x hx
    have hxk : x ≠ k := fun e => off (e ▸ hx)
    rw [off_k x hxk]; exact h.inv.stack x (List.mem_cons_of_mem _ hx)
  · intro x v hx
    by_cases hxk : x = k
    · subst hxk
      rw [at_k] at hx
      injection hx with hx
      exact hx ▸ ⟨h.le, bad⟩
    · rw [off_k x hxk] at hx
      exact h.inv.up x v hx
  · intro x
    by_cases hxk : x = k
    · subst hxk
      rw [bk]
      split
      · exact ⟨h.le, bad⟩
      · exact hB ▸ h.inv.bounds x
    · rw [bx x hxk]; exact h.inv.bounds x
  · intro x
    by_cases hxk : x = k
    · subst hxk
      rw [bk]; split <;> omega
    · rw [bx x hxk]; exact h.inv.less x
  · intro hs
    by_cases hr : r.1 < B k
    · exact ⟨k, hk, by rw [bk, ite_eq_left hr]; exact hr⟩
    · rw [st] at hs
      simp only [hr, decide_false, Bool.false_and, Bool.or_false] at hs
      obtain ⟨x, hx, hl⟩ := h.inv.stale hs
      have hxk : x ≠ k := fun e => by rw [e, hB] at hl; omega
      exact ⟨x, hx, by rw [bx x hxk]; exact hl⟩
  · intro t H _ hH hg
    exact hH k hg r.1 (.inl at_k)

theorem once_spec {p : Prog} {n : Nat} {B : Nat → Nat} (hp : Closed n p) :
    ∀ (fuel : Nat) (stack : List Nat), fuel + stack.length = n → stack.Nodup →
    (∀ x ∈ stack, x < n) → ∀ k s, k < n → Inv p n B stack s →
    Spec p n B stack (.node k) s (once {} p fuel stack k s)
  | fuel, stack, hf, hd, hl, k, s, hk, hs => by
    unfold once
    split
    · rename_i r hr
      exact ⟨Ext.refl s, hs, (hs.up k r hr).1, fun t H _ hH hg => hH k hg r (.inl hr),
        (hs.up k r hr).2⟩
    · rename_i hr
      split
      · rename_i hm
        have hb := hs.same k hr
        have e : Ext s { s with taken := set s.taken k true } :=
          ⟨fun _ _ h => h, fun x h => by dsimp only [set]; split <;> simp_all, rfl⟩
        refine ⟨e, ⟨fun x v h => (hs.agrees x v h).ext e, ?_, hs.same, hs.stack, hs.up, hs.bounds,
          hs.less, hs.stale⟩, (hs.bounds k).1, ?_, (hs.bounds k).2⟩
        · intro x hx
          by_cases hxk : x = k
          · exact .inl (hxk ▸ hm)
          · refine hs.taken x ?_
            simpa [set, hxk] using hx
        · intro t H _ hH hg
          exact hH k hg _ (.inr ⟨by simp [set], hb⟩)
      · rename_i hm
        have hd' : (k :: stack).Nodup := List.nodup_cons.mpr ⟨hm, hd⟩
        have hl' : ∀ x ∈ k :: stack, x < n := by
          intro x hx
          cases List.mem_cons.mp hx with
          | inl e => exact e ▸ hk
          | inr hx => exact hl x hx
        cases fuel with
        | zero =>
          have := Closure.length_le_of_lt n _ hd' hl'
          simp only [List.length_cons] at this
          omega
        | succ fuel =>
          have hs' : Inv p n B (k :: stack) s := by
            refine ⟨hs.agrees, fun x hx => (hs.taken x hx).imp (List.mem_cons_of_mem _) id,
              hs.same, ?_, hs.up, hs.bounds, hs.less, hs.stale⟩
            intro x hx
            cases List.mem_cons.mp hx with
            | inl e => exact e ▸ hr
            | inr hx => exact hs.stack x hx
          exact finish_spec hk hm (eval_spec
            (once_spec hp fuel (k :: stack) (by simp only [List.length_cons]; omega) hd' hl')
            (p k) s (hp k hk) hs')

/-! ### A round, and all of them -/

/-- In a round that is not stale, a derivation shows in every verdict of its value. -/
theorem below_judged {p : Prog} {n : Nat} {B : Nat → Nat} {s : St} (hs : Inv p n B [] s)
    (fresh : s.stale = false) {t : Nat} (ht : 0 < t) :
    ∀ m x, BelowIn p t m x → ∀ v, Val B s x v → v < t
  | 0, _, h, _, _ => h.elim
  | m + 1, x, h, v, hv => by
    have judged : ∀ v, s.judged x = some v → v < t := fun v hv =>
      hs.agrees x v hv t _ ht (below_judged hs fresh ht m) h
    cases hv with
    | inl hv => exact judged v hv
    | inr hv =>
      cases hs.taken x hv.1 with
      | inl h => cases h
      | inr h =>
        obtain ⟨w, hw, h⟩ := h
        have := judged w hw
        cases h with
        | inl h => rw [fresh] at h; cases h
        | inr h => omega

def total (f : Nat → Nat) : Nat → Nat
  | 0 => 0
  | n + 1 => total f n + f n

theorem total_le {f g : Nat → Nat} (h : ∀ x, f x ≤ g x) : ∀ n, total f n ≤ total g n
  | 0 => Nat.le_refl _
  | n + 1 => Nat.add_le_add (total_le h n) (h n)

theorem total_lt {f g : Nat → Nat} (h : ∀ x, f x ≤ g x) : ∀ {n x : Nat}, x < n → f x < g x →
    total f n < total g n
  | 0, _, hx, _ => absurd hx (by omega)
  | n + 1, x, hx, hl => by
    by_cases e : x = n
    · subst e
      have := total_le h x
      simp only [total]; omega
    · have := total_lt h (show x < n by omega) hl
      have := h n
      simp only [total]; omega

theorem settle_right {p : Prog} {n : Nat} {g : G} (hp : Closed n p) (hg : g.Within n) :
    ∀ (rounds : Nat) (B : Nat → Nat), total B n < rounds →
    (∀ x, B x ≤ 2 ∧ ∀ t, t ≤ 2 → B x < t → Bad p t x) →
    ∃ r, settle {} p n rounds B g = some r ∧ r.2.out = false ∧ Right p g r.1
  | 0, _, h, _ => absurd h (by omega)
  | rounds + 1, B, h, hB => by
    have start : Inv p n B [] { bounds := B } :=
      ⟨fun _ _ h => (by cases h), fun _ h => (by cases h), fun _ _ => rfl, fun _ h => (by cases h),
        fun _ _ h => (by cases h), hB, fun _ => Nat.le_refl _, fun h => (by cases h)⟩
    have spec := eval_spec (once_spec hp n [] (by simp) List.nodup_nil (fun _ h => by cases h))
      g _ hg start
    unfold settle
    dsimp only
    split
    · rename_i done
      refine ⟨_, rfl, spec.ext.out, spec.le, fun t h0 ht => ⟨spec.up t ht, fun hb => ?_⟩⟩
      cases done with
      | inl h => omega
      | inr done =>
        cases done with
        | inr h => cases h
        | inl fresh =>
          obtain ⟨m, hb⟩ := G.below_finite hb
          exact spec.agrees t _ h0 (below_judged spec.inv fresh h0 m) hb
    · rename_i more
      simp only [not_or, Bool.not_eq_false] at more
      obtain ⟨x, hx, hl⟩ := spec.inv.stale more.2.1
      have := total_lt spec.inv.less hx hl
      exact settle_right hp hg rounds _ (by omega) spec.inv.bounds

theorem total_two : ∀ n, total (fun _ => 2) n = 2 * n
  | 0 => rfl
  | n + 1 => by simp only [total, total_two n]; omega

/-- The verdict of a func value made from any others is right. A value fails exactly when it has
a reason to, and the search ends. -/
theorem judge_right {p : Prog} {n : Nat} {g : G} (hp : Closed n p) (hg : g.Within n) :
    ∃ r, judge {} p n g = some r ∧ r.2.out = false ∧ Right p g r.1 :=
  settle_right hp hg _ _ (by rw [total_two]; omega) fun _ => ⟨Nat.le_refl _, fun _ _ _ => by omega⟩

/-! ### Order -/

/-- `b` is `a` with the two sides of any of its parts swapped. -/
inductive Reorder : G → G → Prop where
  | refl (g : G) : Reorder g g
  | all {a a' b b' : G} : Reorder a a' → Reorder b b' → Reorder (.all a b) (.all a' b')
  | any {a a' b b' : G} : Reorder a a' → Reorder b b' → Reorder (.any a b) (.any a' b')
  | swapAll {a a' b b' : G} : Reorder a a' → Reorder b b' → Reorder (.all a b) (.all b' a')
  | swapAny {a a' b b' : G} : Reorder a a' → Reorder b b' → Reorder (.any a b) (.any b' a')

theorem Reorder.symm {a b : G} (h : Reorder a b) : Reorder b a := by
  induction h with
  | refl g => exact .refl g
  | all _ _ ha hb => exact .all ha hb
  | any _ _ ha hb => exact .any ha hb
  | swapAll _ _ ha hb => exact .swapAll hb ha
  | swapAny _ _ ha hb => exact .swapAny hb ha

theorem Reorder.keeps_below {a b : G} (h : Reorder a b) {H H' : Nat → Prop} {t : Nat}
    (hh : ∀ k, H k → H' k) : a.Below H t → b.Below H' t := by
  induction h with
  | refl g => exact G.below_mono hh
  | all _ _ ha hb => exact fun h => h.imp ha hb
  | any _ _ ha hb => exact fun h => ⟨ha h.1, hb h.2⟩
  | swapAll _ _ ha hb => exact fun h => h.symm.imp hb ha
  | swapAny _ _ ha hb => exact fun h => ⟨hb h.2, ha h.1⟩

theorem Reorder.keeps_bad {p q : Prog} (h : ∀ k, Reorder (p k) (q k)) {t k : Nat} :
    Bad p t k → Bad q t k := by
  have go : ∀ n k, BelowIn p t n k → BelowIn q t n k := by
    intro n
    induction n with
    | zero => exact fun _ h => h
    | succ n ih => exact fun k => (h k).keeps_below ih
  exact fun ⟨n, hn⟩ => ⟨n, go n k hn⟩

/-- The order of the sources of each value, and of what each factory is given and returns,
does not change the verdict. -/
theorem judge_reorder {p q : Prog} {n : Nat} {g g' : G} (hp : Closed n p) (hq : Closed n q)
    (hg : g.Within n) (hg' : g'.Within n) (h : ∀ k, Reorder (p k) (q k)) (h' : Reorder g g') :
    (judge {} p n g).map (·.1) = (judge {} q n g').map (·.1) := by
  obtain ⟨r, er, _, hr⟩ := judge_right hp hg
  obtain ⟨r', er', _, hr'⟩ := judge_right hq hg'
  have same : ∀ t, 0 < t → t ≤ 2 → (r.1 < t ↔ r'.1 < t) := fun t h0 ht =>
    (hr.2 t h0 ht).trans (Iff.trans
      ⟨h'.keeps_below fun _ => Reorder.keeps_bad h, h'.symm.keeps_below fun _ => Reorder.keeps_bad fun k => (h k).symm⟩
      (hr'.2 t h0 ht).symm)
  rw [er, er']
  have h1 := same 1 (by omega) (by omega)
  have h2 := same 2 (by omega) (by omega)
  have := hr.1
  have := hr'.1
  simp only [Option.map_some, Option.some.injEq]
  omega

end GoroutineCtx.Judge
