import Lean.Data.Json
import GoroutineCtx.Closure.Model
import GoroutineCtx.Judge.Model

/-!
The model as a program, for the differential tests in the Go packages. Each line on stdin is a
JSON object naming a function and its arguments. Each line on stdout is that function's result,
as JSON.

`closure` takes `closures`, the items of each, and `asks`, the closures asked about in turn. An
item is `{share: c}` or `{judge: g}`, and a judgement is `{leaf: b}`, `{param: f}`, `{ask: c}`,
`{and: [g, g]}`, `{or: [g, g]}` or `{within: [f, g]}`. It answers each question (`answers`), and
gives what is remembered of each closure in the end (`memo`). `without` gives the answers that
each rule on what to remember prevents.

`judge` takes `nodes`, the formula of each value, and `root`, the one to judge. A formula is
`{leaf: rank}`, `{node: k}`, `{all: [f, f]}` or `{any: [f, f]}`. It gives the rank of the verdict,
and what the last round knows of each value (`judged`, `bounds`). `without` gives the verdict
without each rule.
-/

open Lean (Json ToJson toJson)
open GoroutineCtx

/-- The two values of the field `k`, if there is one. -/
def pair (j : Json) (k : String) : Option (Except String (Json × Json)) :=
  match j.getObjVal? k with
  | .error _ => none
  | .ok v => some do
    match ← (Lean.fromJson? v : Except String (List Json)) with
    | [a, b] => pure (a, b)
    | _ => throw s!"{k} takes two"

partial def parseG (j : Json) : Except String Closure.G := do
  match j.getObjVal? "leaf", j.getObjVal? "param", j.getObjVal? "ask" with
  | .ok b, _, _ => return .leaf (← Lean.fromJson? b)
  | _, .ok f, _ => return .param (← Lean.fromJson? f)
  | _, _, .ok c => return .ask (← Lean.fromJson? c)
  | _, _, _ =>
    if let some p := pair j "and" then
      let (a, b) ← p
      return .and (← parseG a) (← parseG b)
    if let some p := pair j "or" then
      let (a, b) ← p
      return .or (← parseG a) (← parseG b)
    if let some p := pair j "within" then
      let (f, g) ← p
      return .within (← Lean.fromJson? f) (← parseG g)
    throw s!"not a judgement: {j.compress}"

def parseItem (j : Json) : Except String Closure.Item := do
  match j.getObjVal? "share", j.getObjVal? "judge" with
  | .ok c, _ => return .share (← Lean.fromJson? c)
  | _, .ok g => return .judge (← parseG g)
  | _, _ => throw s!"not an item: {j.compress}"

/-- A depth no stack reaches, as `closureUnheld`. -/
def unheld : Nat := 9223372036854775807

def closure (j : Json) : Except String Json := do
  let closures ← (← j.getObjValAs? (List (List Json)) "closures").mapM fun is => is.mapM parseItem
  let asks ← j.getObjValAs? (List Nat) "asks"
  let table := closures.toArray
  let run (rule : Closure.Rule) :=
    Closure.answers rule (fun c => table.getD c []) unheld closures.length asks { low := unheld }
  let (answers, st) := run {}
  return Json.mkObj [
    ("answers", toJson answers),
    ("memo", toJson ((List.range closures.length).map st.memo)),
    ("without", Json.mkObj [
      ("low", toJson (run { low := false }).1),
      ("seen", toJson (run { seen := false }).1),
      ("free", toJson (run { free := false }).1)])]

partial def parseFormula (j : Json) : Except String Judge.G := do
  match j.getObjVal? "leaf", j.getObjVal? "node" with
  | .ok r, _ => return .leaf (← Lean.fromJson? r)
  | _, .ok k => return .node (← Lean.fromJson? k)
  | _, _ =>
    if let some p := pair j "all" then
      let (a, b) ← p
      return .all (← parseFormula a) (← parseFormula b)
    if let some p := pair j "any" then
      let (a, b) ← p
      return .any (← parseFormula a) (← parseFormula b)
    throw s!"not a formula: {j.compress}"

def judge (j : Json) : Except String Json := do
  let nodes ← (← j.getObjValAs? (List Json) "nodes").mapM parseFormula
  let root ← parseFormula (← j.getObjVal? "root")
  let table := nodes.toArray
  let run (rule : Judge.Rule) : Except String (Nat × Judge.St) :=
    match Judge.judge rule (fun k => table.getD k (.leaf 2)) nodes.length root with
    | some r => pure r
    | none => throw "the rounds ran out"
  let (verdict, st) ← run {}
  let ids := List.range nodes.length
  return Json.mkObj [
    ("verdict", toJson verdict),
    ("judged", toJson (ids.map st.judged)),
    ("bounds", toJson (ids.map st.bounds)),
    ("without", Json.mkObj [
      ("own", toJson (← run { own := false }).1),
      ("again", toJson (← run { again := false }).1)])]

def handle (line : String) : Json :=
  match (do
    let j ← Json.parse line
    match ← j.getObjValAs? String "fn" with
    | "closure" => closure j
    | "judge" => judge j
    | other => throw s!"unknown function {other}" : Except String Json) with
  | .ok r => r
  | .error e => Json.mkObj [("error", toJson e)]

partial def loop (h : IO.FS.Stream) : IO Unit := do
  let line ← h.getLine
  if line.isEmpty then return
  let line := line.trimAscii.toString
  if !line.isEmpty then IO.println (handle line).compress
  loop h

def main : IO Unit := do
  loop (← IO.getStdin)
