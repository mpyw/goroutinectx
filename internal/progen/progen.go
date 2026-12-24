// Package progen generates small Go functions that spawn goroutines, for the
// property tests. A function is held as statements, so that a test can write
// it as a program to analyze or as one to run, and can rewrite it to one that
// does the same.
package progen

import (
	"fmt"
	"strings"

	"pgregory.net/rapid"
)

// StmtKind is a kind of statement.
type StmtKind int

// The kinds of statements.
const (
	// Declare makes the variable Var and sets it to Expr.
	Declare StmtKind = iota
	// Assign sets the variable Var to Expr.
	Assign
	// If runs Body or Else, as a call of cond tells. Each branch has a call of
	// its own, so every path through a function is one it can take.
	If
	// Loop runs Body while a call of cond is true.
	Loop
	// Block runs Body in a scope of its own.
	Block
	// InPlace runs Body in a func literal called in place.
	InPlace
	// Deferred runs Body in a func literal that the function defers.
	Deferred
	// Go starts a goroutine that runs Expr.
	Go
)

// Stmt is a statement. Which fields count depends on its kind.
type Stmt struct {
	Kind StmtKind
	Var  Var
	Expr *Expr
	// Negated makes an If call !cond().
	Negated bool
	Body    []Stmt
	Else    []Stmt
	// Site names a go statement. A rewrite keeps it.
	Site string
}

// Map gives list with each statement replaced by what rewrite gives for it.
// The statements inside one are replaced before it is.
func Map(list []Stmt, rewrite func(Stmt) []Stmt) []Stmt {
	var mapped []Stmt
	for _, s := range list {
		s.Body, s.Else = Map(s.Body, rewrite), Map(s.Else, rewrite)
		mapped = append(mapped, rewrite(s)...)
	}
	return mapped
}

// VarForm is where a variable keeps its func.
type VarForm int

// The forms of variables.
const (
	Plain VarForm = iota
	// Field is the field f of a struct variable.
	Field
	// Elem is an element of an array variable, at a constant index.
	Elem

	varForms
)

// Var is a variable that holds a func.
type Var struct {
	Name string
	Form VarForm
}

func (v Var) String() string {
	switch v.Form {
	case Field:
		return v.Name + ".f"
	case Elem:
		return v.Name + "[1]"
	}
	return v.Name
}

// ExprKind is a kind of func value.
type ExprKind int

// The kinds of func values.
const (
	// Idle is a func literal that does not use ctx.
	Idle ExprKind = iota
	// Uses is a func literal that uses ctx.
	Uses
	// Fresh is a func literal that uses a context.Background().
	Fresh
	// Calls is a func literal that calls the variable Var.
	Calls
	// Read is the variable Var.
	Read
	// Decorated is Arg given to a function whose result only runs it.
	Decorated
	// DecoratedCtx is ctx and Arg given to a function whose result uses ctx
	// and runs Arg.
	DecoratedCtx
	// Wrapped is Arg given to a func literal of the function itself, whose
	// result uses ctx and runs Arg.
	Wrapped
	// Waits is a func literal that waits, and then sends on the channel of
	// the function.
	Waits
)

// Expr is a func value.
type Expr struct {
	Kind ExprKind
	Var  Var
	Arg  *Expr
}

func (e *Expr) String() string {
	switch e.Kind {
	case Idle:
		return "func() { idle() }"
	case Uses:
		return "func() { use(ctx) }"
	case Fresh:
		return "func() { use(context.Background()) }"
	case Calls:
		return "func() { enter(); " + e.Var.String() + "() }"
	case Decorated:
		return "decorate(" + e.Arg.String() + ")"
	case DecoratedCtx:
		return "decorateCtx(ctx, " + e.Arg.String() + ")"
	case Wrapped:
		return "wrap(" + e.Arg.String() + ")"
	case Waits:
		return "func() { wg.Wait(); ch <- 1 }"
	}
	return e.Var.String()
}

// Body draws the statements of a function, which start at least one
// goroutine.
func Body(t *rapid.T) []Stmt { return draw(&generator{t: t, closureSets: true}) }

// FollowedBody is Body with no closure that sets a variable of the function
// around it. The analyzer does not follow such a variable, so it passes.
func FollowedBody(t *rapid.T) []Stmt { return draw(&generator{t: t}) }

// WaiterBody is FollowedBody with goroutines that all wait and then send on
// the channel of the function.
func WaiterBody(t *rapid.T) []Stmt { return draw(&generator{t: t, waiters: true}) }

// Settled reports whether no variable that a func literal may read later, as
// one that is deferred or that Calls gives, is set again once declared. So
// such a literal reads one value whenever it runs.
func Settled(body []Stmt) bool {
	set, late := make(map[Var]bool), make(map[Var]bool)
	var expr func(e *Expr, deferred bool)
	expr = func(e *Expr, deferred bool) {
		switch {
		case e == nil:
			return
		case e.Kind == Calls, e.Kind == Read && deferred:
			late[e.Var] = true
		}
		expr(e.Arg, deferred)
	}
	var stmts func(list []Stmt, deferred bool)
	stmts = func(list []Stmt, deferred bool) {
		for _, s := range list {
			if s.Kind == Assign {
				set[s.Var] = true
			}
			expr(s.Expr, deferred)
			stmts(s.Body, deferred || s.Kind == Deferred)
			stmts(s.Else, deferred)
		}
	}
	stmts(body, false)
	for v := range set {
		if late[v] {
			return false
		}
	}
	return true
}

func draw(g *generator) []Stmt {
	body, vars := g.stmts(2, nil)
	if !g.waiters && len(vars) > 0 && rapid.Bool().Draw(g.t, "join") {
		return append(body, g.join(vars)...)
	}
	return append(body, g.spawn(vars))
}

// join draws a go statement that runs what one of two branches makes of the
// same variable. So one func is judged twice, as it is and inside others
// (#403).
func (g *generator) join(vars []Var) []Stmt {
	read := &Expr{Kind: Read, Var: rapid.SampledFrom(vars).Draw(g.t, "joined")}
	joined := Var{Name: fmt.Sprintf("v%d", g.vars)}
	g.vars++
	branch := func() []Stmt {
		e := read
		if kind := rapid.SampledFrom([]ExprKind{Read, Decorated, DecoratedCtx, Wrapped}).Draw(g.t, "branch"); kind != Read {
			e = &Expr{Kind: kind, Arg: read}
		}
		return []Stmt{{Kind: Assign, Var: joined, Expr: e}}
	}
	g.sites++
	return []Stmt{
		{Kind: Declare, Var: joined, Expr: read},
		{Kind: If, Body: branch(), Else: branch()},
		{Kind: Go, Site: fmt.Sprintf("g%d", g.sites), Expr: &Expr{Kind: Read, Var: joined}},
	}
}

type generator struct {
	t     *rapid.T
	vars  int
	sites int
	// waiters makes every func wait and send.
	waiters bool
	// closureSets lets a closure set a variable it captures.
	closureSets bool
	// outer is the number of variables that the closure being drawn captures.
	outer int
}

// spawn draws a go statement.
func (g *generator) spawn(vars []Var) Stmt {
	g.sites++
	return Stmt{Kind: Go, Site: fmt.Sprintf("g%d", g.sites), Expr: g.expr(2, vars)}
}

// stmts draws a list of statements, and gives the variables in scope at its
// end.
func (g *generator) stmts(depth int, vars []Var) ([]Stmt, []Var) {
	var list []Stmt
	inner := func(closure bool) []Stmt {
		outer := g.outer
		if closure {
			g.outer = len(vars)
		}
		body, _ := g.stmts(depth-1, vars)
		g.outer = outer
		return body
	}
	for range rapid.IntRange(1, 4).Draw(g.t, "statements") {
		kinds := []StmtKind{Declare, Declare, Go}
		settable := vars
		if !g.closureSets {
			settable = vars[g.outer:]
		}
		if len(settable) > 0 {
			kinds = append(kinds, Assign, Assign)
		}
		if depth > 0 {
			kinds = append(kinds, If, If, If, Loop, Block, InPlace, Deferred)
		}
		s := Stmt{Kind: rapid.SampledFrom(kinds).Draw(g.t, "kind")}
		switch s.Kind {
		case Declare:
			s.Expr = g.expr(2, vars)
			s.Var = Var{Name: fmt.Sprintf("v%d", g.vars)}
			if !g.waiters {
				s.Var.Form = VarForm(rapid.IntRange(0, int(varForms)-1).Draw(g.t, "form"))
			}
			g.vars++
			vars = append(vars[:len(vars):len(vars)], s.Var)
		case Assign:
			s.Var = rapid.SampledFrom(settable).Draw(g.t, "var")
			s.Expr = g.expr(2, vars)
		case If:
			s.Body, s.Else = inner(false), inner(false)
		case Go:
			s = g.spawn(vars)
		default:
			s.Body = inner(s.Kind == InPlace || s.Kind == Deferred)
		}
		list = append(list, s)
	}
	return list, vars
}

func (g *generator) expr(depth int, vars []Var) *Expr {
	kinds := []ExprKind{Idle, Uses, Fresh}
	if g.waiters {
		kinds, depth = []ExprKind{Waits}, 0
	}
	if len(vars) > 0 {
		kinds = append(kinds, Read, Read, Read, Calls)
	}
	if depth > 0 {
		kinds = append(kinds, Decorated, DecoratedCtx, Wrapped)
	}
	e := &Expr{Kind: rapid.SampledFrom(kinds).Draw(g.t, "expr")}
	switch e.Kind {
	case Read, Calls:
		e.Var = rapid.SampledFrom(vars).Draw(g.t, "var")
	case Decorated, DecoratedCtx, Wrapped:
		e.Arg = g.expr(depth-1, vars)
	}
	return e
}

// Source is a file of generated functions.
type Source struct {
	Text string
	// Sites names the go statement on each line that has one, as the name of
	// its function, a dot, and its Site.
	Sites map[int]string
}

// Func is a function to write.
type Func struct {
	Name string
	Body []Stmt
	// Buffer is the buffer of the channel that Waits sends on. The function
	// has no channel when it is 0.
	Buffer int
}

// Mode is what a file is written for.
type Mode int

const (
	// Analyze writes go statements.
	Analyze Mode = iota
	// Run writes the same lines, with each go statement as a call of spawn,
	// given the site and the func, each send as a call of send, a call of step
	// before each statement, and a call of enter in each Calls.
	Run
)

// analyzeHeader declares what the functions call. Run leaves these to the
// test, which records the calls.
const analyzeHeader = `
func use(ctx context.Context) { _ = ctx }

func idle() {}

var flag bool

func cond() bool { return flag }
`

const header = `
type holder struct{ f func() }

func decorate(f func()) func() { return func() { f() } }

func decorateCtx(ctx context.Context, f func()) func() {
	return func() {
		use(ctx)
		f()
	}
}
`

// Write writes funcs as a file of the package pkg.
func Write(pkg string, mode Mode, funcs ...Func) Source {
	w := &writer{mode: mode, line: 1, sites: make(map[int]string)}
	w.text("package " + pkg + "\n\nimport (\n\t\"context\"\n\t\"sync\"\n)\n\nvar _ sync.WaitGroup\n")
	if mode == Analyze {
		w.text(analyzeHeader)
	}
	w.text(header)
	for _, f := range funcs {
		w.fn = f.Name
		w.text(fmt.Sprintf("\nfunc %s(ctx context.Context) {\n", f.Name))
		if f.Buffer > 0 {
			w.text(fmt.Sprintf("\tvar wg sync.WaitGroup\n\tch := make(chan int, %d)\n\t_, _ = &wg, ch\n", f.Buffer))
		}
		w.text("\twrap := func(f func()) func() { return func() { use(ctx); f() } }\n\t_ = wrap\n")
		w.stmts(1, f.Body)
		w.text("}\n")
	}
	return Source{Text: w.b.String(), Sites: w.sites}
}

type writer struct {
	mode  Mode
	b     strings.Builder
	line  int
	fn    string
	sites map[int]string
}

func (w *writer) text(s string) {
	if w.mode == Run {
		s = strings.ReplaceAll(s, "ch <- 1", "send(ch)")
	} else {
		s = strings.ReplaceAll(s, "enter(); ", "")
	}
	w.b.WriteString(s)
	w.line += strings.Count(s, "\n")
}

func (w *writer) stmts(depth int, list []Stmt) {
	indent := strings.Repeat("\t", depth)
	nested := func(open string, body []Stmt, end string) {
		w.text(indent + open + "\n")
		w.stmts(depth+1, body)
		w.text(indent + end + "\n")
	}
	for _, s := range list {
		if w.mode == Run {
			w.b.WriteString(indent + "step(); ")
		}
		switch s.Kind {
		case Declare:
			switch s.Var.Form {
			case Field:
				w.text(indent + "var " + s.Var.Name + " holder\n")
			case Elem:
				w.text(indent + "var " + s.Var.Name + " [2]func()\n")
			default:
				w.text(indent + "var " + s.Var.Name + " func()\n")
			}
			w.text(indent + s.Var.String() + " = " + s.Expr.String() + "\n")
			w.text(indent + "_ = " + s.Var.Name + "\n")
		case Assign:
			w.text(indent + s.Var.String() + " = " + s.Expr.String() + "\n")
		case If:
			not := ""
			if s.Negated {
				not = "!"
			}
			w.text(indent + "if " + not + "cond() {\n")
			w.stmts(depth+1, s.Body)
			nested("} else {", s.Else, "}")
		case Loop:
			nested("for cond() {", s.Body, "}")
		case Block:
			nested("{", s.Body, "}")
		case InPlace:
			nested("func() {", s.Body, "}()")
		case Deferred:
			nested("defer func() {", s.Body, "}()")
		case Go:
			name := w.fn + "." + s.Site
			w.sites[w.line] = name
			if w.mode == Run {
				w.text(fmt.Sprintf("%sspawn(%q, %s)\n", indent, name, s.Expr))
			} else {
				w.text(indent + "go " + s.Expr.String() + "()\n")
			}
		}
	}
}
