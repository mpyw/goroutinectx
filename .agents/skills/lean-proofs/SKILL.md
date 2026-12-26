---
name: lean-proofs
description: "Write or change the Lean proofs in goroutinectx's proof/ directory, or port a piece of the analysis to Lean. Read before adding a theorem, changing a definition that Main.lean runs, changing closureCaptures or Judge in internal/flow, reviewing a PR that changes proof/, or answering whether something should be proved."
---

# Proofs in goroutinectx

`proof/verify.sh` checks the mechanics: every file is built, no escape hatch such as `sorry` or `native_decide` is used, and every theorem rests on the standard axioms. This skill covers what no script can judge: whether a theorem says anything.

## Should it be a proof

| The rule | Use |
|----------|-----|
| Goes wrong only on a cycle, or for some order of questions | A proof |
| Has a simple definition to compare with on small inputs | A property test |
| Is a table of cases | A fixture for each case |

What a closure reads from SSA, what a type may hold, and how a call is recognized are tables of cases. Don't port them.

## Model what the code does, prove what it should do

- The model has the state of the code: the stack, what was seen, the depth a verdict was cut at, and what is remembered. A model without them proves a different algorithm
- What is true is defined apart from the model, as `Captures` is by derivations. Never define it by the model's own functions
- The top of the model file says what is left out. When you find that the code does something the model does not have, add it to the model or to that list

## Pair a rule with its counterexample

A rule is needed only when something goes wrong without it. Each rule is a field of `Rule`, and a theorem in `Counter.lean` gives a small input that gets a wrong answer without it. `by decide` proves one.

## Tie it to the Go code

- `Main.lean` runs the model. `TestClosureMatchesLean` and `TestJudgementMatchesLean` compare it with the Go code, on what is remembered too, since a wrong memory may give a right answer for a long time
- The test counts the inputs on which each rule matters, and requires a minimum. Without that, both sides could lose the rule
- `mutants/` has a [mutant](../../../design/implementation.md#mutants) for a bug on each side. Add both for a new rule
- When the two disagree, find which one is wrong before you change either. It may also be the test that reads the input for the model

## Prove it

- State what a wrong intermediate answer may be blamed on, not that it is right. `Excuse` says that a `false` found inside a cycle is wrong only if a closure on the stack captures a context by a lower derivation
- Induct on the height of a derivation to remove a blame on oneself
- `fuel` makes a recursive function total. Prove apart that it never runs out, as `visit_cuts` does
