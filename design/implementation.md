# Implementation notes

This file records design decisions and implementation details. The short, always-loaded instructions are in [AGENTS.md](../AGENTS.md).

## Project Overview

**goroutinectx** is a Go linter that enforces context propagation best practices in goroutines. It detects cases where a [`context.Context`](https://pkg.go.dev/context#Context) is available in function parameters but not properly passed to goroutines and related APIs.

### Supported Checkers

- **goroutine**: Detect `go func()` that doesn't capture/use context
- **errgroup**: Detect [`errgroup.Group.Go()`](https://pkg.go.dev/golang.org/x/sync/errgroup#Group.Go) closures without context
- **waitgroup**: Detect [`sync.WaitGroup.Go()`](https://pkg.go.dev/sync#WaitGroup.Go) closures without context (Go 1.25+)
- **conc**: Detect [conc](https://pkg.go.dev/github.com/sourcegraph/conc) pool closures without context
- **spawner**: Detect calls to spawner functions that pass closures without context
  - Directive: `//goroutinectx:spawner` marks local functions
  - Flag: `-external-spawner=pkg/path.Func` or `-external-spawner=pkg/path.Type.Method` for external functions
- **goroutine-derive**: Detect goroutines that don't call a specified context-derivation function (e.g., `apm.NewGoroutineContext`)
  - Activated via flag: `-goroutine-deriver=pkg/path.Func` or `-goroutine-deriver=pkg/path.Type.Method`
  - OR (comma): `-goroutine-deriver=example.com/a.F1,example.com/b.F2` - at least one must be called
  - AND (plus): `-goroutine-deriver=example.com/a.F1+example.com/b.F2` - all must be called
  - Mixed: `-goroutine-deriver=example.com/a.F1+example.com/a.F2,example.com/b.F3` - (F1 AND F2) OR F3
  - A short name such as `apm.F1` is rejected: each function needs the full import path of its package
  - `run.Config.GoroutineDeriver` and `goroutinectx.Config.GoroutineDeriver` are `[]string`, one OR group per item, with `+` inside an item. The golangci-lint plugin takes a list and rejects a string. Only the flag splits at commas, through `analyzerList`. An empty item, an item that holds a comma, or an empty function joined by `+`, is rejected. `-external-spawner` and `-context-carriers` reject an empty item and an item that holds a comma too, through `typeutil.CheckItem`. The flag drops empty parts before them, so it never gives these errors (#386)
- **gotask**: Detect [gotask](https://pkg.go.dev/github.com/siketyan/gotask/v2) task functions without context derivation (requires `-goroutine-deriver`)
  - `Do*` functions: checks that task arguments call the deriver
  - [`Task.DoAsync`](https://pkg.go.dev/github.com/siketyan/gotask/v2#Task.DoAsync), also on a `CancelableTask`, which embeds `Task`: checks that ctx argument is derived

### Directives

Only `//goroutinectx:name [args]` (a line comment, a lowercase name, no spaces) is a directive (`go/ast.ParseDirective`). Any other comment starting with `goroutinectx:` is reported as malformed, and a directive with a name goroutinectx does not read is reported as unknown. A trailing `// ...` is a reason and is dropped before parsing, as declscope does.

- `//goroutinectx:ignore` - Suppress warnings on its own line, or, written on a line of its own, on the next line. A report on an argument of a call is also silenced by an ignore for the line the call starts
  - Checker-specific: `//goroutinectx:ignore goroutine` or `//goroutinectx:ignore goroutine,errgroup`
  - Valid checker names: `goroutine`, `goroutinederive`, `waitgroup`, `errgroup`, `conc`, `spawner`, `spawnerlabel`, `gotask`
  - A reason follows `//`, or ` - ` for compatibility.
  - Unused ignore detection: reports unused ignore directives

**An unknown checker name is reported, and the directive silences nothing** (#65). Names used to be accepted unchecked. A reason written without a separator, a misspelled name, or `// reason` with no checker became a checker that never reports. The ignore then did nothing, and its only report said "unused ... for checker(s): <the reason>". The whole directive is dropped on one unknown name, as `//declscope:ignore` is. Guessing which part was meant would silence a report nobody asked to silence.

**An ignore is asked only when a report would be made.** The runner used to ask it before running the check. That marked the ignore used on a line with nothing to report, so an ignore that silenced nothing was never reported as unused. `badUnusedIgnore` in `testdata/src/goroutine` passed only because the parse bug above turned its `// want` into a checker name. Checkers return their diagnostics, and the runner asks the ignore at each diagnostic's own line, so a report on an argument is silenced by an ignore at that argument.

**`conc` is a checker name of its own.** The conc checker used to report under `errgroup`, so `//goroutinectx:ignore conc`, listed in the README, never worked. An `errgroup` ignore no longer silences a conc report. Keeping it would leave two names for one checker, and compatibility was not a goal here. The one form kept for compatibility is the ` - ` reason, which the README documented.
- `//goroutinectx:spawner` - Mark a function as spawning goroutines with its func arguments

**The spawner facts come from a separate analyzer, `spawner.Analyzer`, which reads only comments.** A driver runs an analyzer with facts, and everything it requires, on every dependency, the standard library included. When the goroutinectx analyzer itself exported the facts, buildssa ran on every dependency too. On prometheus that took 14.3GB against 8.9GB for SSA of the analyzed packages alone. Now only `spawner.Analyzer` runs on dependencies, and goroutinectx, which has no facts, builds SSA only for the packages analyzed. So in a multichecker or golangci-lint, its SSA is the same one other analyzers share.

Directive matching and file filters use unadjusted positions (`fset.PositionFor(pos, false)`), so a `//line` directive does not move them. Only diagnostics show adjusted positions.

`directive.Scan` reads the directives of a file in one pass over its comments: the ignores, the functions marked spawner, and the comments that do nothing, including an ignore that names an unknown checker. It checks the names against `checkername.All`. It reports those ignores before the other problems of the file, the order the runner has reported them in since #219. The runner and `spawner.Analyzer` both use it. The runner skips a generated file whole, at the file, not at each node. An ignore is marked used only by the runner, on the one ignore that silences a report: the one at the report's line, or else the one at the call it is inside.

## Architecture

```
goroutinectx/
├── analyzer.go                # Main analyzer: flags resolved into run.Config
├── plugin/                    # golangci-lint module plugin: settings resolved into run.Config
├── analyzer_test.go           # Integration tests using analysistest, one table of settings
├── cmd/goroutinectx/          # The command, its end-to-end tests, and the golden check
├── internal/
│   ├── run/                   # Run: every checker over one package, with a Config;
│   │                          # the checker interfaces and the runner that applies ignores
│   ├── checkername/           # Checker names, and checkername.All in table order
│   ├── checkers/              # Checker implementations
│   │   ├── checkers.go        # The one table of checkers (Defs): flags, defaults, builders
│   │   ├── goroutine.go       # go statement checkers (goroutine, goroutinederive)
│   │   ├── spawn.go           # errgroup, waitgroup, conc and spawner checkers
│   │   ├── spawned.go         # The context policy the go statement and callback checkers share
│   │   ├── message.go         # The one table of report formats
│   │   ├── gotask.go          # gotask library checker
│   │   └── spawnerlabel.go    # spawnerlabel checker
│   ├── carrier/               # Context carrier types (-context-carriers)
│   ├── ctxkind/               # Classifier: what counts as a context, built once per pass
│   ├── deriver/               # Matcher for OR/AND deriver matching
│   ├── directive/             # Directive parsing
│   │   ├── ignore/            # //goroutinectx:ignore
│   │   └── spawner/           # //goroutinectx:spawner
│   ├── env/                   # Env: what the checkers read about the pass, built once per pass
│   ├── flow/                  # SSA program, Flow (value sources, one bound per
│   │                          # question), fresh contexts, closure checks,
│   │                          # spawned-function judge, call walker
│   ├── funcspec/              # pkg/path.Func and pkg/path.Type.Method specs
│   ├── registry/              # The one table of supported spawning APIs
│   ├── site/                  # Index: each go statement and call as a Site, built once per pass
│   └── typeutil/              # Pointers, embedded interfaces, package paths
├── testdata/
│   ├── src/                   # Test fixtures, one package each (listed in ARCHITECTURE)
│   └── receivermodule/        # A module and a module it replaces, for which receivers count (#191)
├── docs/                      # Documentation
├── .github/workflows/         # CI configuration
├── .golangci.yaml             # golangci-lint configuration
└── README.md
```

### Key Design Decisions

1. **Type-safe analysis**: Uses [`go/types`](https://pkg.go.dev/go/types) for accurate detection (not just name-based)
2. **Nested function support**: Uses [`inspector.WithStack`](https://pkg.go.dev/golang.org/x/tools/go/ast/inspector#Inspector.WithStack) to track context through closures
3. **Shadowing support**: a closure's context is found from its SSA free variables, not by name
4. **Interface segregation**: call and go statement checker interfaces (no BaseChecker)
5. **Minimal exports**: Only necessary types/functions are exported from `checkers` package
6. **Zero false positives**: Prefer missing issues over false alarms
7. **Multiple context tracking**: Tracks ALL context parameters, not just the first one. If ANY context variable is used, the check passes. Error messages report the first context name for consistency.

### Checker Interface Design

```go
// Separated interfaces, in internal/run. Each returns its reports, and the
// runner applies //goroutinectx:ignore at each report's position.
type goStmtChecker interface {
    Name() checkername.Name
    CheckGoStmt(e *env.Env, ctxName string, s *site.Site) []analysis.Diagnostic
}

type callChecker interface {
    Name() checkername.Name
    CheckCall(e *env.Env, ctxName string, s *site.Site) []analysis.Diagnostic
}

type packageChecker interface {
    Name() checkername.Name
    Check(pass *analysis.Pass, skipFiles map[string]bool) []analysis.Diagnostic
}
```

The set of checkers named by an unused-ignore report is the set of checkers built: their `Name()`s.

The unused-ignore reports come last, sorted by file, line and column, then by message, so every run gives them in the same order (#294). Nothing in the analyzer lets the order of a map decide the order or the content of a report: a walk over a map whose order matters, such as the stores `resolvedPartWrites` finds, also keeps them in a slice in the order found.

`Run` builds one `env.Env` for the pass: the pass, the SSA program, the index of its go statements, calls and function literals (`site.Index`), the context classifier (`ctxkind.Classifier`, which holds the carriers and the module path), the derivers and the spawners. Every checker is built from it and gets it for each node, with the node as a `site.Site`, made once for all the checkers. The only state of a node is `ctxName`, the first context parameter of the nearest enclosing function that has one (`Kinds.ParamNames`), which the messages name. A node outside such a function is not checked.

**What counts as a context.** `internal/ctxkind` is the one place that says it. `Kind` is a set: `Context` (`context.Context`, an interface that embeds it, a type parameter constrained by one), `Carrier` (a type of `-context-carriers`), `Implements` (implements `context.Context`, as a struct that embeds one) and `Holds` (a struct, or a pointer to one, with such a field the analyzed code can set, #191). Each caller names the set it counts (#210): `ctxkind.Param` (a context or a carrier) for the runner, which puts a function under check by its parameters, `ctxkind.Captured` (also `Implements`) for what a closure captures or reads, `ctxkind.Given` (also `Holds`) for a parameter of a spawned closure or a factory and the arguments given to one (a closure parameter of another type counts when the go statement gives it a value built from a context that is not fresh, #252, or, for a func or an interface, a value that counts as the same value captured does, so that a func parameter that cannot be followed passes, `Flow.ClosureArgCapturesContext`, #296, used directly or by a closure inside that captures it, read through the variable SSA spills it to, `spilledLoads`, #322, and a slice, an array, a map or a channel of funcs whose elements the closure runs, judged by the funcs the argument holds: the elements of a slice literal when one passes, a map or a channel the function makes by the rule above, and any other value, which cannot be followed, passes, `closureElemsPass`, #325, and a slice, an array, a map, a channel or a pointer of contexts, or of structs with a context field at any depth, or such a struct, the closure reads a context from, judged the same way by the contexts the argument holds, an element passing unless it is fresh, `closureContextElemsPass`, #338, #341, a local variable, the one a struct value is loaded from, or the array a slice literal is of, judged by every value stored into it and its parts, as `Flow.ResolvedHeldValues` follows them through `resolvedPartWrites`, the call given it not counting as a write, nor a call whose function and other arguments hold no context, as `len(cs)` or `wait(cs)` in another closure or goroutine (`closureGivenOnly`, #357), and passing when it may be written in a way not followed, so `&h` of `h := H{c: context.Background()}` and `[]S{{ctx: context.Background()}}` hold no context, a struct or a pointer to one taking this test in place of `ctxkind.Given` alone (`Flow.ClosureArgHoldsContext`, #351, #343), an argument of either kind read from a variable a closure captures being judged by what the variable holds, `closureCapturedPass`, #346, and a value a closure captures is followed to what it is captured with, with what is put into a value loaded from the variable, as a go statement or a factory call inside a closure gives one, #269, and through a Phi of such values, #297; the deriver checks take a parameter by `Captured`, #256), and `ctxkind.Context` alone where only a real context will do. A value a goroutine gets counts by a wide set, so that when in doubt nothing is reported, and a function is put under check by the narrow one, so that no more functions are checked. The kept differences, and why, are in [ARCHITECTURE](../docs/ARCHITECTURE.md#internalctxkind). `ctxkind.IsFreshCall` (`Background`, `TODO`) and `ctxkind.IsWithCall` (`With*`) name the packages `context` and `golang.org/x/net/context` once.

**Why three interfaces?**
- `goStmtChecker`: For `go` keyword statements (`go func() {}()`)
- `callChecker`: For function calls (`g.Go()`, `wg.Go()`)
- `packageChecker`: For a check over the whole package, run once after the others (spawnerlabel)

The first two are AST-level distinctions: `go` is a statement, function calls are expressions. `Run` tells a checker's kind by the interface its built value has.

### The Checker Table

`checkers.Defs` defines every checker once:

| Field | Meaning |
| --- | --- |
| `Name` | The name its reports are ignored by, and the name of its flag and plugin setting |
| `Default` | Whether it is on when its flag is not set |
| `FlagDoc` | The help of its flag. Empty means no flag and no setting: it is on whenever it can be built (goroutinederive) |
| `NeedsDeriver` | Built only when `-goroutine-deriver` is set (goroutinederive, gotask) |
| `Build` | Builds it from the pass's `env.Env` |

The flags, `goroutinectx.New`'s `unknown checker` error, the plugin's settings (`run.Config.UnmarshalJSON`) and the checkers `Run` builds all come from it. The names `//goroutinectx:ignore` accepts come from `checkername.All`, which lists the same names in the same order; a test checks that. So `directive.Scan` checks the names without importing the checkers. The order is the order `Run` builds the checkers in, and the order an unknown-checker report in an ignore lists them in.

### Goroutine-Related Checkers

Four checkers handle goroutine context propagation:

| Checker | Target | AST Node | Higher-Order Support |
|---------|--------|----------|---------------------|
| goroutine | `go func(){}()` | `*ast.GoStmt` | Yes (`go fn()()`) |
| errgroup | `g.Go(func(){})` | `*ast.CallExpr` | Yes (`g.Go(fn)`, `g.Go(make())`) |
| waitgroup | `wg.Go(func(){})` | `*ast.CallExpr` | Yes (`wg.Go(fn)`, `wg.Go(make())`) |
| spawner | `//goroutinectx:spawner` marked funcs | `*ast.CallExpr` | Yes (func args checked) |

**Supported patterns:**
- Literal: `g.Go(func() { ... })`
- Variable: `g.Go(fn)` where `fn := func() { ... }`
- Call result: `g.Go(makeWorker())` where `makeWorker` returns a func
- Call with ctx: `g.Go(makeWorker(ctx))` - ctx passed to factory. A context other than a fresh `Background()` or `TODO()` of `context` or `golang.org/x/net/context` counts. A named function given only fresh contexts, as `g.Go(makeWorker(context.Background()))` or `go worker(context.TODO())`, is reported, generic or not, and of the analyzed package or another (#223). It is not reported when another argument may hold a context, as `&deps{ctx: ctx}` or a method value `s.run` may (#192), or signals one, as `ctx.Done()` does (#241). Only a value of a basic type, a type made only of basic types, or a function that captures nothing is sure to hold none. A method is judged the same way, its receiver being one of the arguments: `go W{}.waitOr(context.Background(), ...)` with `type W struct{}` is reported, and one whose receiver may hold a context is not (#274). The function may be a value every source of which, as `Flow.Sources` follows it through a Phi, is a named function, as `w := worker; if c { w = worker }; go w(context.Background())` (#305). A factory closure is not reported either, since it may get ctx from what it captures
- Method expression or method value: `(*errgroup.Group).Go(g, fn)`, `goFn := (*errgroup.Group).Go` or `goFn := g.Go` - the callback after the receiver is checked. A variable that holds one, called in a closure or a range-over-func body, is followed to the one value it can hold, by `Flow.Sources` (`site.Index.called`, #275). A variable that can hold more than one value is not followed, and passes
- Directive: Functions marked with `//goroutinectx:spawner` check their func arguments

**How a spawned value is resolved.** The checkers find the `ssa.Go` or `ssa.Call` of the AST node (`site.Index`; a call in the range expression of a range-over-func loop is in the function around the loop, not in its yield function, #254), and take the SSA value of the spawned function or callback argument. `flow.Judge` takes its sources from `e.Flow.Sources`, which follows it back through Phi nodes and loads of local variables, and what a factory it calls returns from `e.Flow.Returns`, to each function literal, and runs the same SSA check an inline literal gets. So a variable, a `var` declaration, a branch and a factory are all checked like the literal itself, and only the value that reaches the call counts: a later assignment does not. A load in a closure of a variable of the function around it sees the stores that reach the closure's creation and every store after it, since the closure may run later. A closure that runs at once, a function literal called in place or the body of a range-over-func loop, sees only the stores that reach the call that runs it, and so does a closure inside it when each closure between them is called in place or deferred (#272). A struct field, an element at a constant index and a map value at a constant key are followed the same way, as parts of the variable they are in, so a store to the field after the struct literal counts and one replaced before the spawn does not (#116). A map a closure captures is followed into it the same way, with the updates of the map literal that the closure sees (#302), as long as the variable that holds it is set once and every value loaded from it is only looked up: a map updated through the variable, replaced, or copied to a variable passed on is not followed. A struct made with `&T{}` is followed through the variable that holds its address, as long as no closure writes it. A value it cannot follow passes: a parameter, an interface method, a variable a closure writes, a variable whose address is passed on.

**One engine follows values.** `flow.Flow`, built once per pass and held by `env.Env`, is the only code that follows a value back to where it comes from. `Flow.Sources(v)` gives each source with its kind and whether the list is complete. It never looks through a call, so `IsFreshContext` does not. `Flow.CapturedSources(v)` reads a variable a closure captures by every value stored to it, and `Flow.Returns(fn)` gives what a function returns with the sources of each. `Judge`, `IsFreshContext`, the closure checks, `ResolvedSliceElems` and the gotask derive checks are folds over these. A question to `Flow` may do 4096 steps, shared with the questions it asks in turn, and what it finds is remembered for the pass unless a bound cut it short. A new check that follows a value asks `e.Flow`; it does not walk Phi nodes or stores itself.

**What a closure counts as a context.** `Flow.ClosureCapturesContext` reads the closure's free variables. A captured context counts unless every value it can hold is a fresh `context.Background()` or `TODO()`, and so does a carrier that is a context too, or a value of a type that implements `context.Context` (#210). A context read from a field or an element of a captured value is judged the same way, with the part resolved as above (#182). An element of a map (`Lookup`, and the comma-ok form through `Extract`), a range over a map (`Range`, `Next`, `Extract`), a receive from a channel (`UnOp` `<-`, and a range over a channel), and a type assertion, comma-ok or not, are parts too (#253). What they read is not followed, so it is never fresh and counts, as a slice element at an index that is not constant does. A captured value whose type implements `context.Context` counts as a context, and so does a method called on a captured value that returns a context, as `req.Context()` does. A method called on a captured value that has a context in a field counts too (#184), and so does a call that takes such a value as any argument, as `handle(s)` or `srv.serve(name, s)`, or as an interface (#227). So does a slice, an array, a map, a channel or a pointer of contexts, carriers or such structs, at any depth, given to a call, as `slices.Values(cs)` or `use(cs)` (`closureContainsContexts`, #344), when the contexts it holds may not be fresh, as `closureContextElemsPass` judges them, or it is built from a context that is not fresh, as `Flow.InvolvesContext` follows what is put in a map or a channel. A slice of `*testing.T` does not count, by the #191 rule. A builtin such as `append` does not count. The callee is not looked into, so a value that holds only a fresh context passes, as a function or method spawned directly with `go s.run()`, `go handle(s)` or `g.Go(s.run)` does. A captured value of an interface type other than a context or a carrier, given to a call as the receiver of an interface method or as any argument, is judged by the values it can be (#240). Each value `Flow.CapturedSources` and then `Flow.Sources` give is judged by the conversion that makes it: a `MakeInterface` of a type that, past its pointers, is `Captured` or `Holds` counts, a `ChangeInterface` is judged by the interface it changes, a context counting unless it is fresh, and a nil constant holds nothing. Any other value, or a list that is not complete, as a parameter, a field of one, the result of a call or a type assertion, counts only when its interface type is declared in the analyzed package or module (`ctxkind.Classifier.DeclaredInModule`), the test of #191 for a field the analyzed code can set, with the fallback of #215 when the module is not known: any package outside the standard library. Only there can the analyzed code have put a value with a context. So `go func() { r.Run() }()` with a parameter `r` of an interface of the module passes, as `go r.Run()` does, and one with a `net.Conn` parameter, or an `error` from a call given to `errors.Is`, is reported. `error` and `any` have no package, so they never count. A captured value made by a call of the standard library, not an interface method, given a context that is not fresh, in an argument or as the receiver, as `Flow.InvolvesContext` judges each, counts when its type, past its pointers, is a struct with a context field of any package, exported or not (`ctxkind.Classifier.HasContextField`, #257). `exec.CommandContext(ctx, ...)`, `http.NewRequestWithContext(ctx, ...)` and `req.WithContext(ctx)` put `ctx` in a field the analyzed code cannot read, so `go func() { _ = cmd.Run() }()` passes as `go cmd.Run()` does. The #191 rule still holds for a value not made so, as a `*testing.T` parameter. A call of another package may take the value out of ctx, as `zerolog.Ctx(ctx)` gives the `*zerolog.Logger` stored there, whose context field is not ctx; counting it dropped the golden report minder `internal/reminder/metrics_server.go:62`. A type of the module is judged by `Holds` instead. A value of an interface or a func type is left to the rules above, since a `net.Conn` a dial given ctx made holds no ctx after the dial. A go statement's argument counts a call result of such a type too. This does not depend on the closures up the stack or on the factories being followed, so the verdict memo of #239 holds. Outside the closure, a factory given a value built from a context passes, as `ctxkind.Involves` judges it: through the operands of the argument, and through what is put into a variable, a struct, an array, a slice, a map or a channel it is made from. So `wrap(ctxRunner{ctx})` as an interface, a channel a closure using ctx is sent on, and a map literal of such closures pass (#240).

**A func value a closure runs is judged as if it were spawned directly** (#228). A func value the closure calls, or gives to a call that is not of a builtin, read from a variable it captures or from a field or an element of one, counts when `spawnedContextPolicy` passes it at `flow.SiteCaptured`. That site has the rules of a spawned function, so a value it cannot follow passes, as a parameter, a field of a parameter, an element at an index that is not constant, a value of a map or a channel, or a type assertion (#253), or a result of a call with several results. A func read from a map, a channel or a type assertion of a captured parameter of a factory followed from a call does not pass, as the parameter does not: the call gives it no func that passes, as `runFromChan(ch)` with a channel of funcs without ctx. A parameter that is a slice, an array, a map or a channel of funcs is followed to what the innermost such call gives it (`Flow.called` keeps the calls), and passes when `closureElemsPass` passes that, as when it is a parameter of the caller and cannot be followed: `go runFromChan(c)()` with a parameter `c` passes, as `go func() { f := <-c; f() }()` does (#327). A factory call given a context that is not fresh passes, and a named function given only a fresh context fails. A func value that can be only named functions or methods, method expressions, or method values whose receiver cannot hold a context, as `run := work` or `run := W{}.work` gives (#337), and that the closure uses only by calling it with a fresh context and nothing else that may hold one, does not pass, as the same function called by its name does not (`closureReader.callsNamedOnlyFresh`, #324). It differs in one rule: a closure that takes a context does not pass for that alone, since the closure that runs it gives it its arguments. `flow.judgeCaptured` reads the captured variable with `Flow.CapturedSources`, and a free variable of an outer closure out to the function that makes it. A func only compared, as with `nil`, does not count. A closure reached again through a func value it captures is not judged twice (`Flow.closures`). A captured closure that captures a context still counts on its own, as before, so a variable that may hold one closure with a context and one without passes. Only the values a load in the closure can read count, so a closure replaced before this one is made does not (#405). The result of a call the closure calls in place, as `runFromChan(ch)()`, in its own body or in a closure it runs in place, is judged at `flow.SiteCaptured` the same way (`closureRunsPassingResult`, #300), so it passes as `go runFromChan(ch)()` does: a factory given a context or a value that holds one passes, and what the factory returns is followed. The iterator call of a range-over-func loop is left to its body.

**A signal of a context counts as the context** (#229). `Flow.SignalsContext` reports whether a source of a value is the channel of a `Done` call on a context, or the cancel func that a call `ctxkind.IsCancelCall` accepts gives second (`WithCancel`, `WithCancelCause`, `WithTimeout`, `WithDeadline` and the `Cause` forms, of `context` or `golang.org/x/net/context`). The context the signal comes from must not be fresh. A closure counts a captured channel that signals a context, read as `Flow.CapturedSources` reads it, and so does a channel read from a part of a captured value. A go statement counts an argument that signals a context, given to a parameter of the closure it runs. A named function or a factory given one is not taken as given only a fresh context, so `go worker(context.Background(), ctx.Done())` passes as the literal form does (#241). A cancel func is a func value, so `Judge` judges it as a source: it passes when the context it is made from is not fresh, and fails otherwise. This holds whether the cancel func is spawned directly or called in a closure, so `go cancel()` with a cancel func of `context.Background()` is reported. A channel that cannot be followed, such as a parameter, does not count. A cancel func that cannot be followed passes, like any func value that cannot be followed.

**A goroutine that only waits and signals passes** (#230). `Flow.IsWaiter` tells one: its function makes at least one wait that takes no context (`sync.WaitGroup.Wait`, `errgroup.Group.Wait`, `(*exec.Cmd).Wait`, `(*os.Process).Wait`, and the `Wait` of conc), and otherwise only closes a channel, sends on a channel that cannot block, stores, branches and returns. It has no loop: no block that can be reached again from itself, as `waiterInLoop` tells. A loop made with `goto` may have two entries, so that no block of it dominates the others, and it is a loop all the same (#365). A function literal it calls or defers in place, as `flow.Runs` goes into one, is part of it: the literal's body must have the same shape, with no loop, and its waits and sends count with the function's own, so a send in the literal and one outside it are two sends (#282). So is a closure it calls through a variable it captures, as `go func() { run() }()` calls `run`: each closure the variable can hold must have the same shape, the fewest waits of one and the most sends of one counting, as only one of them runs (`waiterCallees`, #321). A closure it makes for any other use, as one called twice or started in a goroutine, fails. Only the closure spawned is judged this way, by `spawnedWaiterPasses`, in `spawnedContextPolicy` at `flow.SiteSpawned`, which the goroutine, errgroup, waitgroup, conc and spawner checkers use. A func value a closure runs does not pass for being a waiter, as #228 counts it only for what it carries. goroutinederive and gotask are unchanged: a deriver is still required. `spawnedContextPolicy` takes `spawnedWaiterPasses` only when no deriver is set, so with `-goroutine-deriver` a callback must still capture ctx or call the deriver, as a go statement must (#243). `-report-waiters` (`run.Config.ReportWaiters`, `env.Env.ReportWaiters`) turns the rule off.

The rule stops where a waiter can leak when ctx is cancelled. A receive from a channel is not a wait: the goroutine could select on `ctx.Done()`, and it blocks for ever when nothing is sent. A send counts as a signal only when it cannot block: it is a case of a select with a default, or it is the closure's only send outside a select, on a channel made with a constant buffer of at least one, as `Flow.CapturedSources` and `Flow.Sources` follow it, that has room for it (#242). The variable it is read from must be set on every path: SSA makes `var ch chan T` as a variable with no store, so the nil channel it holds is none of the values `Flow.Sources` gives, and `resolvedMayBeUnset` tells whether some path from where a variable is made reaches the load, or the closure's creation, with no store, through the loads of the values stored to it too (#364). `waiterChanSends` counts the sends on the channel from its `MakeChan`: in the function that makes it, through the variable it is stored to, and in each closure that captures it. A send in a select counts too, as it fills the buffer all the same. The count is made once for each channel in a pass, as every sender on it asks (`waiterCountedSends`, remembered in `Flow.chanSends`), and stops once it passes the buffer; which block reaches which is found once for all the sites it compares (`waiterReach`), so hundreds of senders on one channel take milliseconds, not minutes (#366). More sends than the buffer holds fail, and so does a send in a loop, a closure made in a loop or used more than once, a closure used other than as the function of a go statement or of a direct or deferred call, or as the func given to a `Go` of errgroup, `sync.WaitGroup` or conc, which run it once (`waiterRunsOnce`, #255), and any other use of the channel than a receive, `close`, `len` or `cap`, such as giving it to a call or sending it on another channel. A closure may reach its one use through a Phi outside a loop that is used once in turn, as `run := f; if c { run = g }; go run()` (`waiterRunSite`, #298), or through a local variable a closure captures, stored outside a loop, to the one load of it, as `run := f; func() { go run() }()` or `go func() { run() }()` (`waiterSpilledLoads`, #321), or to several loads, each in another closure that captures it, when all of those closures run at one site, as `run := func() { send() }; if c { run = func() { send() } }; go run()`: they are alternatives, and each load is followed to its one use in turn (#345). The same holds when those closures run at sites that exclude each other (`waiterExclusive`), as `if c { go func() { send() }() } else { go func() { send() }() }` (#350). Two sites in different functions are compared where those functions run: a site in a closure is lifted to the site that runs the closure (`waiterLift`), until both are in one function, so `if c { func() { go func() { send() }() }() } else { ... }` and `if c { go func() { func() { send() }() }() } else { ... }` are alternatives too (#354). Several loads in one closure are followed to their sites the same way, so `p := run; if c { p = run }; go p()` runs `run` once (#356), and the variable is then the site of each closure stored to it. A closure used directly at several sites that exclude each other, each outside a loop and running it once, as `if c { go send() } else { go send() }`, has its own instruction as its site (`waiterAlternativeUses`, #355). Closures run at sites in one function count as a path through it would run them (`waiterMostSends`, #350): a site outside a loop runs at most once and only when its block is reached, so only the sites on one path, each reaching the next, run together, and the most sends of such a chain count. Two go statements in the branches of an `if` are alternatives, and a go statement in a branch and one after the `if` are not. Each closure that captures the variable must be made outside a loop and run once in turn, and the load be outside a loop of its function. Other values stored to the variable are alternatives, as for a Phi. The closures a Phi joins and that one use runs are alternatives: only the most sends of one of them count, not their sum. Without that, two goroutines sending on a buffer of one, or senders started in a loop, would leave a send blocked after the first receive. A send on an unbuffered channel blocks for ever once the caller has returned on `ctx.Done()`, and so may one on a channel that cannot be followed, such as a parameter. A wait of the list ends without ctx when what it waits for does, and those goroutines and processes are checked where they start.

**A parameter of a factory followed from a call does not pass for being a parameter.** `judgement.call` follows what a factory returns only after it has found that the call gives it no func that passes (the decorator rule). So a parameter of that factory holds such a func, and `judgement.source` fails it while `Flow.called` marks the factory. An instance of a generic factory is marked by its origin, as `judgement.factory` judges the origin and the parameter belongs to it, so `go recoverWrapG[int](func() {})()` is reported as its non-generic twin is (#271). `go identityFunc(func() {})()` and the closure a decorator returns, which runs the func it is given, are reported. A parameter of any other function still passes.

**A func given to a factory is judged only as if it were spawned directly** (#405). `judgement.decorated` does so. `spawnedContextPolicy.FactoryCall` leaves func arguments out, as `ctxkind.Involves` counts every value put into a variable, before and after the call.

**A value judged again in one question gets the same verdict again** (#403). `judgement.once` remembers it. A value still being judged passes, which ends a cycle. When it then does not pass, what was judged by that is judged again, with the worse verdict in its place, until nothing changes (`judgement.settle`, #408). A value judged before must not pass for that: `judgeAny` drops the `Fail` of a func given to a decorator that passes, and the same func may be spawned as it is on another branch. The verdict is kept with the call whose factory is being judged, as a parameter of the factory is judged by what that call gives it.

**Only a context field the analyzed code can set counts for a receiver** (#191). That is a field that is exported, or that is declared in the analyzed package or in another package of its module (`pass.Module`, by import path prefix). Counting every field made `go func() { t.Log("x") }()` pass, as `*testing.T`, `*http.Request` and `*exec.Cmd` hold a context of their own in an unexported field, which is not `ctx`. When the driver does not give the module (`pass.Module` is nil or has no path, as in GOPATH mode), a field of any package outside the standard library counts, since it may be of the module and a report there could be false. A package is of the standard library when the first element of its path has no dot, as `testing` and `net/http`. So `*testing.T`, `*http.Request` and `*exec.Cmd` are still reported. golangci-lint v2 gives the module: its runner sets `Pass.Module` from `packages.Module`, and asks for `packages.NeedModule`. The `patterns` tests run in GOPATH mode and so take the path without a module. `testdata/receivermodule` runs in module mode, with a second module through `replace`, to test the module path.

**A method spawned directly is still not judged by its receiver.** `go t.Log("x")` and `g.Go(h.Run)` pass whatever the receiver holds, as before #184. The fixtures mark this `[NOTCHECKED]`. Judging them by the same rule would be consistent, but it would report every method spawned directly on a receiver without a settable context, as `go w.loop()` on a type with no context field, which is a change of its own. Only a method given a fresh context, and no other argument that may hold one, is judged by its receiver (#274). A method value, as `run := w.loop; go run(context.Background())`, is judged the same way, by the receiver the bound method wrapper holds (#323). A method expression, as `go W.loop(W{}, context.Background())`, is its method, with the receiver as the first argument (#337). `Flow.IsNamedFuncWithoutContext` tells all of these.

**`-report-callee-without-context` reports a named function given no context.** It is off by default (`run.Config.ReportCalleeWithoutContext`, `env.Env.ReportCalleeWithoutContext`). Only the goroutine checker reads it, in `Goroutine.propagates`, beside `spawnedGivesNamedFuncOnlyFreshContext`. A go statement whose sources are all named functions, methods, method expressions or method values passes today, as `Judge` gives `Unknown` for them. `spawnedReportsCalleeWithoutContext` fails such a call when `Flow.NamedFuncsWithoutContext` tells that none of them can get a context. No parameter of the signature is of `ctxkind.Given`. So a callee that takes a context, a carrier or an interface that embeds `context.Context` is left alone. No argument, receiver, or receiver a method value holds is tied to a context, as `contextTiedTo` judges it. A value of `ctxkind.Given` counts, as a context or a struct with a context field does. A fresh context can only go to a parameter of `ctxkind.Given`, which the signature rule has ruled out. So does a value built from ctx (`Flow.InvolvesContext`), as an `*exec.Cmd` of `exec.CommandContext(ctx, ...)` is. So does a value built from a signal of ctx (`Flow.SignalsContext`), as `ctx.Done()` or `&T{done: ctx.Done()}` is (`contextInvolvesOrSignals`). The OSS run found the second form in cloudflared `orchestration/orchestrator.go:99`. A func counts when it may hold a context (`ctxkind.Classifier.MayHold`), so one that cannot be followed counts. An interface counts by `closureReader.interfaceMayHold`. A callee that only waits and signals still passes, as `spawnedWaiterPasses` tells, unless `-report-waiters` is set. A func literal, a func value that cannot be followed and an interface method are not named functions, so they are judged as before. So is a method value or a method expression of an interface method, as `f := c.Close` or `io.Closer.Close` (`contextAbstractMethod`). An instance of a generic function or method has no body of its own, so `contextFuncBody` gives its generic origin for `spawnedWaiterPasses` to read. The errgroup, waitgroup, conc and spawner checkers do not read the flag. The fixtures are `reportcallee/`, and `reportcalleewaiters/` with `-report-waiters` too.

**spawner Directive:**
```go
//goroutinectx:spawner
func runWithGroup(g *errgroup.Group, fn func() error) {
    g.Go(fn)  // fn is spawned as goroutine
}

func caller(ctx context.Context) {
    runWithGroup(g, func() error {
        // Warning: should use ctx
        return nil
    })
}
```

**spawnerlabel asks for the directive only where it does something** (#377, #378). The spawner checker checks the func arguments at each call of a marked function. So the directive matters only on a function that runs a func argument of its caller in a goroutine. `SpawnerlabelChecker.findSpawnCall` walks what the function runs with `flow.Runs`, goroutines and returned closures included. It counts a go statement by its func value and its arguments (`RunCall.IsGo`). It counts a call of a registry API, of a marked spawner or of an external spawner by its arguments. A value counts when `spawnerlabelOrigin.fromParam` tells that it comes from a func parameter of the function checked (`spawnerlabelFuncParams`). That is the parameter, or a load of an element of a variadic one. A closure with a free variable that comes from one counts too. So does the result of a call of one, or of a call given one. Only an argument of a func type, or of a slice of one, is followed. So `go sub.f(convert(v))` with a func parameter `convert` is not taken as running it. It reads each value through `Flow.CapturedValues` and then `Flow.Sources`, and walks nothing itself. A receiver is not a func parameter, and neither is a func parameter of a literal inside the function. A factory's parameter bound in the closure it returns is not followed to the factory's call, so `makeWorker(task)()` passes (`limitationFactoryGivenParamRun`). The unneeded report is the other side of the same rule. A marked function is reported when it runs no func parameter so and `spawnerlabelOnlyCalled` holds: each func parameter is only called in place, or not used. Any other use, as a send on a channel, a store, or an interface call, may run it where the checker cannot see. So such a label is left alone rather than reported. Before #377 the checker asked for the directive on any function that passed any func value, its own literal too, and never counted a go statement.

**Known Limitations:**
- Channel receives - can't trace func from channel
- `interface{}` type assertion - can't trace func through type assertion
- A variable written by a closure - not followed, so it passes
- A func value that cannot be followed passes, whether it is spawned directly or called inside a closure

### Derive Function Matching

`internal/deriver/` parses the OR groups of `-goroutine-deriver` (a `[]string`) into a `deriver.Matcher`, with `deriver.NewMatcher`. `Original` joins the groups with commas, as the flag spells them. Used by:
- `goroutinederive`: checks `go func()` calls
- `gotask`: checks gotask task functions and DoAsync calls

```go
// Matcher holds OR groups of AND groups of function specifications.
type Matcher struct {
    OrGroups [][]funcspec.Spec // Each group must have ALL specs called
    Original string            // Original flag value for messages
}

// MatchesFunc reports whether fn is any of the derivers.
func (m *Matcher) MatchesFunc(fn *types.Func) bool
```

`flow.ClosureCallsDeriver(fn, matcher, given...)` walks a goroutine's function with `flow.Runs`, which also goes into the body of a range-over-func loop (the synthetic `range-over-func yield` closure SSA passes to the iterator), keeping whether it is deferred, and tells whether an OR group is fully called at its start (`FoundAtStart`) or only in defer (`FoundOnlyInDefer`). `given` are the functions called for it before it starts, in the arguments of its `go` statement. `Flow.ClosureDerives(fn, matcher, funcs, given...)`, which the goroutinederive checker asks, also judges each func value the function calls by `funcs`, as if it were spawned directly, at `SiteCaptured` (#299): a captured `fn()`, a field `s.fn()`, or a call result such as `factory()()` or `decorate(fn)()`. One called at the start that passes, or cannot be followed, as a parameter, counts as the deriver called at the start. One that fails only in defer, or passes but is deferred, counts as the deriver called only in defer. A named function or an interface method called is not looked into, and the iterator of a range-over-func loop is left to its body. A closure reached again through a func value it calls fails, as it adds nothing.

**Parsing Logic:**
- `example.com/pkg.F1,example.com/pkg.F2` → OR: either F1 or F2
- `example.com/pkg.F1+example.com/pkg.F2` → AND: both F1 and F2
- `example.com/pkg.A+example.com/pkg.B,example.com/pkg.C` → Mixed: (A AND B) OR C

### gotask Checker

The gotask checker handles the [gotask](https://pkg.go.dev/github.com/siketyan/gotask/v2) library:

| Target | Check |
|--------|-------|
| `gotask.Do*` functions | Task arguments (2nd+) must call deriver in their body |
| `Task.DoAsync` | Context argument (1st) must be derived |
| `CancelableTask.DoAsync` | The `Task.DoAsync` it embeds, judged the same way |
| `Parallel`, `ParallelSettled`, `Race` | Every task it is given must call the deriver, as each runs in a goroutine of its own |
| `Then`, `Catch` | The task or the function it is given must call the deriver, as both run in one goroutine |

`gotaskPolicy` handles a combinator in `Call`, so it does not fall to the factory rules, which pass a callee without a body.

A task is followed back by `Flow.Sources`, through a variable that holds its address too: `p` of `p := &task`, read in a closure as `(*p).DoAsync(ctx, nil)`, is followed to the stores of `task` (#273). The resolver does this for any value, so a func read through a captured pointer is judged too. A variable written through the pointer is not followed.

A task a call of any other function gives, a factory, is followed to what the factory returns, by `Flow.Returns`, and passes when every task it returns derives: `task := mk(); task.DoAsync(ctx, nil)` is judged as the `gotask.NewTask` in `mk` (#287). A task the factory returns with other results, as `t` of `t, err := mk()`, is judged by what it returns at the task's index, by `Flow.ReturnsAt` (#290). A generic factory is judged by its origin. A factory that can't be followed passes, as a func value of a parameter, a variable whose address is passed on, or a function with no body does.

**Key insight:** Since gotask tasks run as goroutines, they need to call the deriver function inside their body - there's no way to wrap the context at the call site.

**Known Limitations:**
- A slice expanded with `...` is judged by its elements when they can be traced: a slice literal, in a variable or not, `gotask.TasksFrom(...)`, or the slices a function returns. A slice made by any other call, as `lo.Map(ids, mk)`, passes when one of the call's callbacks gives a task that calls the deriver, in a variable or not (#270). A call given no callback passes when its callee can't be followed, as a func variable of the package, a func parameter, an interface method or a function with no body, as a task factory that can't be followed does (#301). A slice a closure captures is judged by the slices stored to it, as `Flow.CapturedSources` reads it: one a call made is judged by the call rule above (#304), and any other passes when it can't be traced (#263). A variable that holds one of several slices, a Phi, passes when each slice it may hold does. Any other slice whose elements can't be traced, as a parameter or `s` of `s := arr[:]`, passes, as a func value that can't be followed does (#316)
- A task from an interface method can't be traced, so it is reported
- A combinator given a slice of tasks whose elements can't be traced, as a slice parameter, passes

## Development Commands

```bash
# Run ALL tests (ALWAYS use this before committing)
./test_all.sh

# Run golangci-lint
golangci-lint run ./...

# Format code
go fmt ./...
```

> [!IMPORTANT]
> Always use `./test_all.sh` before committing. It runs all tests and golangci-lint.

## Releasing

Releases are cut from GitHub Actions, never locally:

- **Tag and Release** (`tag_and_release.yml`) — the normal path: creates the `vX.Y.Z` tag, then builds and publishes.
- `tag.yml` / `release.yml` are the two halves, dispatchable on their own when a tag already exists.

`release.yml` runs goreleaser (`.goreleaser.yaml`) once for all six targets — darwin/linux/windows x amd64/arm64, `CGO_ENABLED=0` — and uploads the archives plus `checksums.txt` to the release. Those assets are what makes `mise use -g "github:mpyw/goroutinectx"` work, so a release with no assets breaks the documented install path. goreleaser is pinned to 2.17.1: 2.18.0 attests every build artifact, which fails the job.

Validate config changes with `goreleaser check`, and dry-run with `goreleaser release --snapshot --clean --skip=publish`.

## Adding a New Checker

1. Add the checker to `internal/checkers`, and its name to `internal/checkername`, both as a constant and in `checkername.All`:
```go
type MyChecker struct{}

func (*MyChecker) Name() checkername.Name { return checkername.My }

// For call expression checks. A spawning API goes in the table in
// internal/registry, with this checker's name. s gives the callee, and each
// argument with its SSA value. The message format goes in message.go.
func (c *MyChecker) CheckCall(e *env.Env, ctxName string, s *site.Site) []analysis.Diagnostic {
    // Return nil for a call it does not check, else one diagnostic per
    // report, at its own position
}

// OR for go statement checks
func (c *MyChecker) CheckGoStmt(e *env.Env, ctxName string, s *site.Site) []analysis.Diagnostic { ... }
```

2. Add its `Def` to `checkers.Defs` in `internal/checkers/checkers.go`, at the same place as in `checkername.All` (see [The Checker Table](#the-checker-table)). That gives it its flag, its `goroutinectx.New` and plugin setting, and its place in `Run`. A checker that is not a go statement or call checker implements `packageChecker`

3. Add its variant of each case in `testdata/src/patterns/` that it can express, and its own cases in `testdata/src/<name>/` (see [Where a Test Case Goes](#where-a-test-case-goes))

4. Add a case to the table of `TestAnalyzer` in `analyzer_test.go`

## Testing Strategy

- Use `analysistest` for all analyzer tests
- Test fixtures use `// want` comments for expected diagnostics
- Each fixture function's doc comment starts with its kind and a title (see [Test Case Comments](#test-case-comments))
- Cases that several checkers share are in `testdata/src/patterns/`, one file per pattern (see [Where a Test Case Goes](#where-a-test-case-goes))
- A checker's own directory may split its cases into `basic.go`, `advanced.go` and `evil.go` (see [Testdata Naming Conventions](#testdata-naming-conventions))

- `TestAnalyzer` is one table: each case builds its analyzer with `goroutinectx.New(cfg)` and runs in parallel. Do not set the flags of the global `goroutinectx.Analyzer` in a test; a test of the flags themselves builds its own with `AnalyzerWithFlags` (`export_test.go`)

### Golden Check

`TestGolden` in `cmd/goroutinectx/golden_test.go` runs the analyzer over `$GOROOT/src` and a few real modules at pinned commits, and compares the sorted reports with `cmd/goroutinectx/testdata/golden/<name>.txt`. Each report is `relative/path.go:line:col: message`, with `GOOS=linux GOARCH=amd64 CGO_ENABLED=0`, so the files are the same on every machine.

| Command | What it does |
|---------|--------------|
| `GOROUTINECTX_GOLDEN=1 go test -count=1 -run TestGolden ./cmd/goroutinectx` | Checks the reports |
| `GOROUTINECTX_GOLDEN=update go test -count=1 -run TestGolden ./cmd/goroutinectx` | Rewrites the golden files |

- It is skipped when `GOROUTINECTX_GOLDEN` is not set. `./test_all.sh` and the `Golden` CI job set it
- The first run clones the modules into `.cache/golden/` (gitignored) and downloads their dependencies. Later runs take about 75 seconds on a laptop
- `goroot.txt` depends on the Go version in its first line. With another toolchain that case is skipped with a message. CI reads the version from that line
- To add a module, or move one to a newer commit, edit `goldenModules` and update

> [!IMPORTANT]
> A refactor must keep the golden diff empty. A change that changes reports on purpose updates the golden files in the same commit, and says why in its message.

### Which Check to Use

| You want to know | Use |
|------------------|-----|
| One pattern is reported, or passes | A fixture in `testdata/src` |
| The code agrees with a simple definition on small inputs | A property test in `internal/flow` |
| Two ways to write the same code get the same reports | A rewrite in `metamorphic_test.go` |
| A report is true of a run of the code | `oracle_test.go` |
| Nothing changes on real code | The [golden check](#golden-check) |
| A rule is right on every input, however large or cyclic | A proof in `proof/` |
| A test can fail at all | A [mutant](#mutants) |

A proof is for a rule whose mistakes need a cycle or a certain order of questions, as those escape tests. It costs the most, so use it last. A rule with a finite table of cases needs a test, not a proof.

### Mutants

Each patch in `mutants/` is a known bug. [mutpatch](https://github.com/mpyw/mutpatch) seeds one at a time in a copy of the repository, and requires its `Check` to fail. `.mutpatch.yaml` says what each check reads, so an edit elsewhere keeps the results.

> [!NOTE]
> Leave a full run to CI. Each mutant builds the code with its bug, so a local run fills the Go build cache.

- When you fix a bug that a guard prevents, add a mutant that removes the guard. Its folder is that of the file with the bug
- When no test catches a bug yet, add an `Open` trailer that names what will catch it. The mutant fails once a test does, so it can't be forgotten
- When a refactor moves the code, the mutant says `INCONCLUSIVE`. Make its diff again
- `mutpatch --run '#403'` runs only the ones whose path or text matches
- The ones whose name starts with `lean` need `lake` on the path. mutpatch builds the model itself

### Property Tests

The `*_property_test.go` files check claims on generated programs with [rapid](https://pkg.go.dev/pgregory.net/rapid). Each compares the code with an answer found another way, never with a copy of the code.

| Claim | Compared with |
|-------|---------------|
| The stores a load reads, and whether a variable may be unset | Every state a forward run of the function can reach |
| The most sends of one run, and sites that exclude each other | The same |
| What a remembered answer is, a question cut by the bound included | A new `Flow` for each question |
| Which closures capture a context, on any graph of closures | Reachability on the graph |
| Which groups of `-goroutine-deriver` a closure calls | Sets of functions, on every small input |
| The verdict of values made from each other, in either order | Every value passes, until nothing changes |

- The Property tests job of CI draws 1000 inputs. Locally the default is 100, or set `RAPID_CHECKS`
- A test named `...Inputs` draws from fixed seeds and requires a minimum of each shape, so that a property can't pass for having nothing to check

### Tests on Generated Programs

`internal/progen` draws small functions that spawn goroutines. Two tests give them to the whole analyzer.

- `metamorphic_test.go` rewrites a function to one that does the same, or changes the order of the functions. The reports must stay the same
- `oracle_test.go` also runs the functions. Its harness, `testdata/oracle/main.go.txt`, takes each path up to a bound, and starts each goroutine at once or some steps later. It writes only to its output and needs no module

| The oracle requires | Otherwise |
|---------------------|-----------|
| A go statement whose goroutines never use ctx is reported | A missed report (#403, #405) |
| One whose goroutines all use ctx passes, in a settled function | A false report |
| A waiter that passes never sends on the channel in a run where a send finds it full | A leaked goroutine passes (#242) |

- A function is settled when no variable that a closure reads later is set again. In any other function, a closure is judged by every value it may read once it is made, so a false report is possible
- A go statement that starts both kinds of goroutine may pass, as a variable that may hold a closure with ctx counts as ctx. The oracle only counts these

### Proofs

`proof/` holds Lean 4 proofs. `./proof/verify.sh` builds them and checks that no step is assumed.

| File in `proof/GoroutineCtx/` | Says |
|------|------|
| `Closure/Model.lean` | What `closureCaptures` does, as a Lean program |
| `Closure/Exact.lean`, `Closure/Fuel.lean` | Any questions about closures, in any order, get the right answers (`answers_right`), and what a pass remembers is right |
| `Closure/Counter.lean` | Each rule on what to remember is needed |
| `Judge/Model.lean` | What `judgement` does (`settle`, `once`, `judgeAll`, `judgeAny`), as a Lean program |
| `Judge/Exact.lean` | A judgement ends, and fails exactly when some value has a reason to (`judge_right`). The order of sources never matters (`judge_reorder`) |
| `Judge/Counter.lean` | Without the rule of #403, or that of #408, a func that fails passes |

- A proof is about the model, not the Go code. `TestClosureMatchesLean` and `TestJudgementMatchesLean` run both on generated inputs, and compare the answers and what is remembered:
  ```bash
  ./proof/verify.sh
  GOROUTINECTX_LEAN_MODEL=$PWD/proof/.lake/build/bin/gctxmodel go test -tags leanmodel -run 'MatchesLean$' ./internal/flow
  ```
- The top of each model says what it leaves out. A proof says nothing about that
- When you change a rule that is in a model, change the model and the proof in the same pull request

### Where a Test Case Goes

| The case | Put it in |
|----------|-----------|
| More than one of goroutine, errgroup, waitgroup and spawner can express it | `testdata/src/patterns/`, in the file for its pattern, with every checker's variant under one `// ===== <case> =====` heading |
| Only one checker has it, such as `TryGo` or `go fn()()()` | `testdata/src/<checker>/` |
| The same, but it needs `-goroutine-deriver` | `testdata/src/patternsderive/` |
| It needs a flag, and only one checker has it | The directory of the test that sets that flag, such as `goroutinederive/` |

In `patterns`, each checker's variant is a function of its own. When two variants would have the same name, every one of them takes the checker as a suffix: `goodNoContextParamGoroutine`, `goodNoContextParamErrgroup`, `goodNoContextParamWaitGroup`. Put the variants in the order goroutine, errgroup, waitgroup, spawner. A case that a checker lacks then shows as a gap in the group.

## Code Style

- Follow standard Go conventions
- Use [`go/analysis`](https://pkg.go.dev/golang.org/x/tools/go/analysis) framework
- Prefer [`inspector.WithStack`](https://pkg.go.dev/golang.org/x/tools/go/ast/inspector#Inspector.WithStack) over [`ast.Inspect`](https://pkg.go.dev/go/ast#Inspect) for traversal
- Type utilities go in `internal/typeutil/`; what counts as a context goes in `internal/ctxkind/`
- `internal/checkers` exports only what other packages use: `Defs`, `Def`, `Settable`, and the checker types `Defs` builds. Every other name is unexported
- Prefix file-specific variables with checker name (e.g., `gotaskConstructor`)

### Comment Guidelines

**Comments should inform newcomers, not document history.**

- Bad: `// moved from evil.go - this is higher-order function`
- Bad: `// refactored in session 5`
- Good: `// tests basic go fn()() pattern`
- Good: `// cross-function tracking not supported`

**When NOT to comment:**
- Refactoring moves (where something came from)
- Session/date information
- Obvious code behavior

**When to comment:**
- WHY something exists (design rationale)
- `[LIMITATION]` markers for known gaps
- Non-obvious behavior that would confuse readers

**Exception:** Major architectural changes that affect understanding may warrant brief explanation, but prefer updating documentation (AGENTS.md, design/implementation.md, ARCHITECTURE.md) over inline comments.

### LIMITATION Comment Format

Test cases that document known analyzer limitations use the `[LIMITATION]:` format:

```go
// [LIMITATION]: Captured map that holds only a fresh context
//
// What a captured map holds is not followed, so a context read from it
// counts even when it is only fresh, and it passes. It should be reported.
func limitationCapturedMapFreshCtxGoroutine(ctx context.Context, k string) {
    m := map[string]context.Context{"a": context.Background()}
    go func() { use(m[k]) }()
}
```

This case is in `testdata/src/patterns/nesting.go`.

## Documentation Strategy

| File | Purpose | Git Tracked |
|------|---------|-------------|
| `AGENTS.md` | Short repository instructions | Yes |
| `design/implementation.md` | Detailed implementation decisions | Yes |
| `docs/` | Detailed design docs, API references, user-facing documentation | Yes |
| `TASKS.md` | Temporary session notes, in-progress work, handoff context | No (gitignored) |

**Principle**: Design decisions, architecture diagrams, and anything useful for future development goes in git-tracked files. `TASKS.md` is ephemeral scratch space for the current session only.

## File Organization

**Proactive file organization is mandatory.** When creating new files or adding symbols to existing files, always evaluate:

1. **Naming consistency**: Does the name follow existing conventions in the directory?
2. **Location appropriateness**: Is this the right directory/package for this content?
3. **File consolidation**: Should this be merged with an existing file?
4. **File splitting**: Is this file getting too large or handling too many concerns?

### Testdata Naming Conventions

Files in `testdata/src/patterns/` are named for their pattern. Most other directories have one file named for the directory, such as `resolve/resolve.go`. A few split their cases by complexity:

| Directory | Files |
|-----------|-------|
| `goroutine/`, `gotask/`, `goroutinederiveand/`, `goroutinederivemixed/` | `basic.go`, `advanced.go`, `evil.go` |
| `errgroup/` | `basic.go`, `evil.go` |
| `spawnerlabel/` | `basic.go`, `evil.go`, and a file for each special case |
| `conc/`, `externalspawner/` | `basic.go` |

When a directory grows past one file, split it this way:

**File Classification Principle:**

Classification is based on **human intuition** - "would a developer write this daily?"

| File | Criterion | Content |
|------|-----------|---------|
| `basic.go` | Daily patterns | Patterns you write and see every day |
| `advanced.go` | Real-world but not daily | Production patterns that are common but not routine |
| `evil.go` | Adversarial | Unusual patterns that test analyzer limits |

**Classification Guidelines:**

1. **basic.go** - Daily patterns (1-level nesting max)
   - Simple good/bad cases (direct context use vs. no use)
   - 1-level goroutine (`go func() { ... }()`)
   - Variable shadowing
   - Ignore directives (`//goroutinectx:ignore`)
   - Multiple context parameters
   - Direct function calls (`go doSomething(ctx)`)

2. **advanced.go** - Real-world complex patterns (production code, but not daily)
   - Defer patterns (deferred cleanup, recovery)
   - Loop patterns (for, range with goroutines)
   - Channel operations (send/receive, select)
   - WaitGroup patterns
   - Method calls on captured objects
   - Control flow (switch, conditional goroutines)

3. **evil.go** - Adversarial patterns (tests analyzer limits)
   - 2+ level goroutine nesting
   - Higher-order functions (`go fn()()`, `go fn()()()`)
   - IIFE (Immediately Invoked Function Expression)
   - Interface method calls
   - `[LIMITATION]` cases documenting analyzer boundaries
   - Goroutines in expressions, deferred functions

**Decision Tree:**

```
Is it 1-level goroutine with straightforward code?
├─ Yes → basic.go
└─ No → Is it a production pattern (defer, loops, channels, WaitGroup)?
         ├─ Yes → advanced.go
         └─ No → evil.go (nesting 2+, go fn()(), IIFE, [LIMITATION])
```

### Trigger Points for Reorganization
- **New file creation**: Consider if existing file should be renamed/split
- **Symbol addition**: Check if file is growing beyond single responsibility
- **Test addition**: Verify test file naming matches pattern

## Test Case Comments

The `// want` comments are the assertions. The doc comment of each fixture function says what kind of case it is, on its first line:

| First line | Meaning |
|------------|---------|
| `// [BAD]: <title>` | Should report. Has a `// want` |
| `// [GOOD]: <title>` | Should not report |
| `// [LIMITATION]: <title>` | The analyzer gets this case wrong. The comment says how, and the `// want` comments record what it does today |
| `// [NOTCHECKED]: <title>` | The analysis cannot follow the value. The `// want` comments record what it does instead |

A helper function needs no such line.

## Quality Improvement Cycle

When improving code quality, follow this iterative cycle:

### Phase 1: QA Engineer - Evil Edge Case Testing
- Add thorough, adversarial test cases that push the analyzer to its limits
- Cover edge cases: deep nesting, closures, loops, conditionals, type conversions
- Mark failing cases with `[LIMITATION]:` comments explaining the gap
- Document what the ideal behavior should be vs current behavior

### Phase 2: Implementation Engineer - Address Limitations
- Review all `[LIMITATION]` comments and attempt to resolve them
- Prioritize fixes that improve real-world detection accuracy
- When a limitation is resolved, remove the comment and update the test expectation
- Document truly unfixable limitations

### Phase 3: Code Style Engineer - Refactoring Review
- Review code for clarity, maintainability, and consistency
- Categorize each suggestion:
  - **Should not do**: Would harm readability or add unnecessary complexity
  - **Either way**: Neutral impact, matter of preference
  - **Should do**: Clear improvement to code quality
- Implement all "Should do" items first, then "Either way" items
- Only skip "Should not do" items

**Code Style Engineer Principles:**

1. **Namespace Pollution Intolerance**: The code style engineer strongly opposes "ad-hoc namespace pollution" common in Go's conventional compromises. When a package handles multiple concerns, generic names that only reflect one concern risk collisions. Solutions:
   - Use prefixes to disambiguate
   - Split into separate packages when concerns are distinct enough

2. **Design Pattern Advocate**: The code style engineer loves design patterns and actively proposes their application when encountering ad-hoc code. Particularly favors:
   - **Strategy Pattern** for AST traversal with pluggable behaviors
   - **Visitor Pattern** for tree-structured data processing
   - **Factory Pattern** for creating checker instances

3. **Responsibility Boundary Enforcement**: The code style engineer is strict about clear responsibility boundaries. Each function/type should have a single, well-defined purpose. Cross-cutting concerns should be handled through composition or dependency injection, not ad-hoc parameter passing.

4. **Export/Unexport Discipline**: The code style engineer is particular about visibility. Everything should be unexported by default; only export what is genuinely needed by external packages. Internal helpers, implementation details, and intermediate types must remain unexported to maintain encapsulation.

5. **Method vs Function Discipline**: For packages focused on a single concern, avoid unnecessary methods. Functions are preferred unless:
   - The method genuinely operates on the receiver's state
   - Grouping as methods provides clearer semantic organization
   - Namespace protection is needed (defensive programming)

   If a method doesn't use its receiver, either:
   - Convert it to a function if appropriate
   - Omit the receiver name (use `_`) to signal intentional non-use
   - Keep as method if semantic grouping justifies it (document why)

   **Function → Method Conversion Guideline:**
   When the first argument is clearly the "subject" of the operation, convert to a method:
   - `func doSomething(cctx *CheckContext, target *ast.Expr)` → `func (cctx *CheckContext) doSomething(target *ast.Expr)`
   - The "subject" is the entity performing the action, not just providing context

   **Keep as function** when:
   - There are 2+ arguments and it's unclear which is the "subject"
   - Example: `closureFindFieldInAssignment(cctx, assign, v, fieldName)` - multiple subjects makes method conversion unclear

### Phase 4: Newbie - Naive Questions
Become a complete beginner who has never seen the code. Ask genuinely confused questions:
- "Why are there two checker interfaces? Can't we just use one?"
- "What does 'higher-order function support' mean?"
- "I don't understand why nested closure context doesn't count"
- "What's the flow when I call the analyzer?"

The goal is to identify knowledge gaps and unclear abstractions. Don't pretend to understand - if something is confusing, it needs better documentation.

### Phase 5: Teacher Duo - Explanation & Documentation
The **Implementation Engineer** and **Design Pattern Advocate** collaborate to answer the Newbie's questions:
- Explain concepts step-by-step, building from fundamentals
- Use analogies and diagrams where helpful
- Identify which explanations belong in which document

**Documentation Outputs:**

| Document | Purpose | Style |
|----------|---------|-------|
| `docs/ARCHITECTURE.md` | Precise technical specification | Reference-oriented, complete |
| `docs/TUTORIAL.md` | Step-by-step learning guide | Beginner-friendly, progressive |

Both documents must be kept in sync - when code changes, update both:
- ARCHITECTURE.md: What it is (accurate specification)
- TUTORIAL.md: How to understand it (pedagogical progression)

### Repeat
Continue the cycle until:
- No new meaningful edge cases can be found
- All addressable limitations are resolved
- Code style meets quality standards
- Newbie questions are answered in documentation
- Both reference and tutorial docs are current

## Related Projects

- [zerologlintctx](https://github.com/mpyw/zerologlintctx) - Zerolog context propagation linter
- [ctxweaver](https://github.com/mpyw/ctxweaver) - Code generator for context-aware instrumentation
- [gormreuse](https://github.com/mpyw/gormreuse) - GORM instance reuse linter
- [contextcheck](https://github.com/kkHAIKE/contextcheck) - Detects [`context.Background`](https://pkg.go.dev/context#Background)/[`context.TODO`](https://pkg.go.dev/context#TODO) misuse
