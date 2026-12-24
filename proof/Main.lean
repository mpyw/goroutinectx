import Lean.Data.Json
import GoroutineCtx.Closure.Model

/-!
The model as a program, for the differential tests in the Go packages. Each line on stdin is a
JSON object naming a function and its arguments. Each line on stdout is that function's result,
as JSON.

`closure` takes `closures`, the items of each, and `asks`, the closures asked about in turn. An
item is `{share: c}` or `{judge: g}`, and a judgement is `{leaf: b}`, `{param: f}`, `{ask: c}`,
`{and: [g, g]}`, `{or: [g, g]}` or `{within: [f, g]}`. It answers each question (`answers`), and
gives what is remembered of each closure in the end (`memo`). `without` gives the answers that
each rule on what to remember prevents.
-/

open Lean (Json ToJson toJson)
open GoroutineCtx

partial def parseG (j : Json) : Except String Closure.G := do
  let pair (k : String) : Option (Except String (Json × Json)) :=
    match j.getObjVal? k with
    | .error _ => none
    | .ok v => some do
      match ← (Lean.fromJson? v : Except String (List Json)) with
      | [a, b] => pure (a, b)
      | _ => throw s!"{k} takes two"
  match j.getObjVal? "leaf", j.getObjVal? "param", j.getObjVal? "ask" with
  | .ok b, _, _ => return .leaf (← Lean.fromJson? b)
  | _, .ok f, _ => return .param (← Lean.fromJson? f)
  | _, _, .ok c => return .ask (← Lean.fromJson? c)
  | _, _, _ =>
    if let some p := pair "and" then
      let (a, b) ← p
      return .and (← parseG a) (← parseG b)
    if let some p := pair "or" then
      let (a, b) ← p
      return .or (← parseG a) (← parseG b)
    if let some p := pair "within" then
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

def handle (line : String) : Json :=
  match (do
    let j ← Json.parse line
    match ← j.getObjValAs? String "fn" with
    | "closure" => closure j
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
