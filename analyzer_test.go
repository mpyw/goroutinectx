package goroutinectx_test

import (
	"cmp"
	"fmt"
	"go/token"
	"os"
	"path/filepath"
	"slices"
	"strings"
	"testing"
	"time"

	"golang.org/x/tools/go/analysis/analysistest"

	"github.com/mpyw/goroutinectx"
)

// The deriver and carrier settings that the fixtures are written for.
const (
	analyzerApmDeriver      = "github.com/my-example-app/telemetry/apm.NewGoroutineContext"
	analyzerNewrelicDeriver = "github.com/newrelic/go-agent/v3/newrelic.Transaction.NewGoroutine+" +
		"github.com/newrelic/go-agent/v3/newrelic.NewContext"
	analyzerEchoCarrier = "github.com/labstack/echo/v4.Context"
	// analyzerReqCarrier is a carrier that is a context.Context too.
	analyzerReqCarrier = "github.com/example/reqctx.Context"
)

// TestAnalyzer runs each fixture package with the settings it is written
// for. Each case builds its own analyzer with New, so the cases share no
// settings and run in parallel.
func TestAnalyzer(t *testing.T) {
	t.Parallel()
	label := map[string]bool{"spawnerlabel": true}
	tests := []struct {
		name string
		cfg  goroutinectx.Config
		// dir is the testdata directory, analysistest.TestData() when empty.
		dir  string
		pkgs []string
	}{
		// The cases that every checker shares, side by side: the goroutine,
		// errgroup, waitgroup and spawner variants of each.
		{name: "patterns", pkgs: []string{"patterns"}},
		// The goroutines that only wait and signal of patterns, reported
		// (#230).
		{name: "reportwaiters", cfg: goroutinectx.Config{ReportWaiters: true}, pkgs: []string{"reportwaiters"}},
		// Go statements that call a named function given no context, with
		// -report-callee-without-context.
		{name: "reportcallee", cfg: goroutinectx.Config{ReportCalleeWithoutContext: true, ContextCarriers: []string{analyzerEchoCarrier}}, pkgs: []string{"reportcallee"}},
		// Its named functions that only wait and signal, with
		// -report-waiters too.
		{name: "reportcalleewaiters", cfg: goroutinectx.Config{ReportCalleeWithoutContext: true, ReportWaiters: true}, pkgs: []string{"reportcalleewaiters"}},
		{name: "patternsderive", cfg: goroutinectx.Config{GoroutineDeriver: []string{analyzerApmDeriver}}, pkgs: []string{"patternsderive"}},
		// In module mode, a method of a captured value counts when its
		// context field is unexported but of the analyzed module, and not
		// when it is of another module (#191).
		{name: "receivermodule", dir: "receivermodule", pkgs: []string{"./use"}},
		{name: "goroutine", pkgs: []string{"goroutine"}},
		{name: "errgroup", pkgs: []string{"errgroup"}},
		// Closures given through variables, resolved through SSA (#82, #83),
		// and context parameters given a fresh context (#84).
		{name: "resolve", pkgs: []string{"resolve"}},
		{name: "resolvederive", cfg: goroutinectx.Config{GoroutineDeriver: []string{analyzerApmDeriver}}, pkgs: []string{"resolvederive"}},
		{name: "waitgroup", pkgs: []string{"waitgroup"}},
		// How //goroutinectx:ignore is read (#65).
		{name: "ignoreforms", pkgs: []string{"ignoreforms"}},
		{name: "conc", pkgs: []string{"conc"}},
		{name: "goroutinederive", cfg: goroutinectx.Config{GoroutineDeriver: []string{analyzerApmDeriver}}, pkgs: []string{"goroutinederive"}},
		// AND: all must be called (Transaction.NewGoroutine + NewContext).
		{name: "goroutinederiveand", cfg: goroutinectx.Config{GoroutineDeriver: []string{analyzerNewrelicDeriver}}, pkgs: []string{"goroutinederiveand"}},
		// Mixed: (Transaction.NewGoroutine AND NewContext) OR
		// apm.NewGoroutineContext.
		{name: "goroutinederivemixed", cfg: goroutinectx.Config{GoroutineDeriver: []string{analyzerNewrelicDeriver, analyzerApmDeriver}}, pkgs: []string{"goroutinederivemixed"}},
		{name: "carrier", cfg: goroutinectx.Config{ContextCarriers: []string{analyzerEchoCarrier, analyzerReqCarrier}}, pkgs: []string{"carrier"}},
		{name: "carrierderive", cfg: goroutinectx.Config{ContextCarriers: []string{analyzerEchoCarrier}, GoroutineDeriver: []string{analyzerApmDeriver}}, pkgs: []string{"carrierderive"}},
		{name: "spawner", pkgs: []string{"spawner"}},
		// Spawner directives across packages (#89) and on any doc comment
		// line (#85).
		{name: "spawnerfact", pkgs: []string{"spawnerfact"}},
		// -spawnerlabel with the directive on any doc comment line (#85).
		{name: "spawnerlabeldoc", cfg: goroutinectx.Config{Checkers: label}, pkgs: []string{"spawnerlabeldoc"}},
		// Calls of generic functions and of methods of generic types (#86),
		// and generic methods (Go 1.27).
		{name: "generics", pkgs: []string{"generics"}},
		// generics for gotask, with a deriver.
		{name: "genericsderive", cfg: goroutinectx.Config{GoroutineDeriver: []string{analyzerApmDeriver}}, pkgs: []string{"genericsderive"}},
		// -spawnerlabel with generic spawners (#86).
		{name: "genericslabel", cfg: goroutinectx.Config{Checkers: label}, pkgs: []string{"genericslabel"}},
		{name: "directive", pkgs: []string{"directive"}},
		{name: "externalspawner", cfg: goroutinectx.Config{ExternalSpawner: []string{
			"github.com/example/workerpool.Pool.Submit",
			"github.com/example/workerpool.Run",
		}}, pkgs: []string{"externalspawner"}},
		{name: "spawnerlabel", cfg: goroutinectx.Config{Checkers: label}, pkgs: []string{"spawnerlabel"}},
		// -spawnerlabel with an external spawner, given a literal and a
		// func parameter (#377).
		{name: "spawnerlabelexternal", cfg: goroutinectx.Config{Checkers: label, ExternalSpawner: []string{
			"github.com/example/workerpool.Run",
		}}, pkgs: []string{"spawnerlabelexternal"}},
		// -spawnerlabel with external spawners declared in the package
		// checked, with no directive (#383).
		{name: "spawnerlabelown", cfg: goroutinectx.Config{Checkers: label, ExternalSpawner: []string{
			"github.com/example/spawnerlabelown.Pool.Submit",
			"github.com/example/spawnerlabelown.Start",
		}}, pkgs: []string{"github.com/example/spawnerlabelown"}},
		{name: "gotask", cfg: goroutinectx.Config{GoroutineDeriver: []string{analyzerApmDeriver}}, pkgs: []string{"gotask"}},
		// Generated files are skipped.
		{name: "filefilter", pkgs: []string{"filefilter"}},
		// //line directives do not move ignore and spawner directives.
		{name: "linedirective", pkgs: []string{"linedirective"}},
		// Generated files with //line directives are still skipped.
		{name: "linedirectivegen", pkgs: []string{"linedirectivegen"}},
		{name: "linedirectivelabel", cfg: goroutinectx.Config{Checkers: label}, pkgs: []string{"linedirectivelabel"}},
	}
	for _, tt := range tests {
		t.Run(tt.name, func(t *testing.T) {
			t.Parallel()
			dir := analysistest.TestData()
			if tt.dir != "" {
				dir = filepath.Join(dir, tt.dir)
			}
			a, err := goroutinectx.New(tt.cfg)
			if err != nil {
				t.Fatal(err)
			}
			analysistest.Run(t, dir, a, tt.pkgs...)
		})
	}
}

// TestUnusedIgnoreOrder runs the ignoreforms fixture several times, and
// checks that its unused ignores, in two files, are reported in the order of
// their positions each time (#294).
func TestUnusedIgnoreOrder(t *testing.T) {
	t.Parallel()
	a, err := goroutinectx.New(goroutinectx.Config{})
	if err != nil {
		t.Fatal(err)
	}
	var first []string
	for run := range 5 {
		var got []token.Position
		var lines []string
		for _, r := range analysistest.Run(t, analysistest.TestData(), a, "ignoreforms") {
			for _, d := range r.Diagnostics {
				if !strings.HasPrefix(d.Message, "unused goroutinectx:ignore") {
					continue
				}
				pos := r.Pass.Fset.Position(d.Pos)
				got = append(got, pos)
				lines = append(lines, fmt.Sprintf("%s: %s", pos, d.Message))
			}
		}
		if len(got) < 2 {
			t.Fatalf("run %d: got %d unused ignores, want several", run, len(got))
		}
		sorted := slices.IsSortedFunc(got, func(a, b token.Position) int {
			return cmp.Or(cmp.Compare(a.Filename, b.Filename), cmp.Compare(a.Line, b.Line), cmp.Compare(a.Column, b.Column))
		})
		if !sorted {
			t.Errorf("run %d: unused ignores out of order:\n%s", run, strings.Join(lines, "\n"))
		}
		if first == nil {
			first = lines
		} else if !slices.Equal(lines, first) {
			t.Errorf("run %d: unused ignores differ from the first run:\n%s\nwant:\n%s", run, strings.Join(lines, "\n"), strings.Join(first, "\n"))
		}
	}
}

// TestFlags checks that the flags of the analyzer reach its run: the
// carrierderive fixture passes only with both -context-carriers and
// -goroutine-deriver set.
func TestFlags(t *testing.T) {
	t.Parallel()
	a := goroutinectx.AnalyzerWithFlags()
	for name, value := range map[string]string{
		"context-carriers":  analyzerEchoCarrier,
		"goroutine-deriver": analyzerApmDeriver,
		"external-spawner":  "github.com/example/workerpool.Run",
		"spawnerlabel":      "false",
	} {
		if err := a.Flags.Set(name, value); err != nil {
			t.Fatal(err)
		}
	}
	analysistest.Run(t, analysistest.TestData(), a, "carrierderive")
}

// TestFlagReportWaiters checks that -report-waiters reaches the run: the
// reportwaiters fixture is reported only with it set (#230).
func TestFlagReportWaiters(t *testing.T) {
	t.Parallel()
	a := goroutinectx.AnalyzerWithFlags()
	if err := a.Flags.Set("report-waiters", "true"); err != nil {
		t.Fatal(err)
	}
	analysistest.Run(t, analysistest.TestData(), a, "reportwaiters")
}

// TestFlagReportCalleeWithoutContext checks that
// -report-callee-without-context reaches the run.
func TestFlagReportCalleeWithoutContext(t *testing.T) {
	t.Parallel()
	a := goroutinectx.AnalyzerWithFlags()
	for name, value := range map[string]string{
		"report-callee-without-context": "true",
		"context-carriers":              analyzerEchoCarrier,
	} {
		if err := a.Flags.Set(name, value); err != nil {
			t.Fatal(err)
		}
	}
	analysistest.Run(t, analysistest.TestData(), a, "reportcallee")
}

// TestReportCalleeOff runs the reportcallee fixture without
// -report-callee-without-context. Its go statements are not reported, and
// only its ignore goes unused.
func TestReportCalleeOff(t *testing.T) {
	t.Parallel()
	a, err := goroutinectx.New(goroutinectx.Config{ContextCarriers: []string{analyzerEchoCarrier}})
	if err != nil {
		t.Fatal(err)
	}
	rec := &analyzerUnmet{}
	var unused int
	for _, r := range analysistest.Run(rec, analysistest.TestData(), a, "reportcallee") {
		for _, d := range r.Diagnostics {
			if strings.HasPrefix(d.Message, "unused goroutinectx:ignore") {
				unused++
				continue
			}
			t.Errorf("%s: reported without the flag: %s", r.Pass.Fset.Position(d.Pos), d.Message)
		}
	}
	if unused != 1 {
		t.Errorf("got %d unused ignores, want 1", unused)
	}
	if rec.errors == 0 {
		t.Error("the fixture's expectations were met without the flag")
	}
}

// analyzerUnmet counts the errors analysistest reports, instead of failing.
type analyzerUnmet struct{ errors int }

func (r *analyzerUnmet) Errorf(string, ...any) { r.errors++ }

// TestFlagRejectsShortName checks that a function or a carrier with no
// import path is rejected when the flag is set (#90, #122).
func TestFlagRejectsShortName(t *testing.T) {
	t.Parallel()
	a := goroutinectx.AnalyzerWithFlags()
	for _, flag := range []string{"goroutine-deriver", "external-spawner", "context-carriers"} {
		if err := a.Flags.Set(flag, "apm.NewGoroutineContext"); err == nil {
			t.Errorf("-%s=apm.NewGoroutineContext was accepted", flag)
		}
		if got := a.Flags.Lookup(flag).Value.String(); got != "" {
			t.Errorf("-%s holds %q after a rejected value", flag, got)
		}
	}
	if err := a.Flags.Set("goroutine-deriver", "context.WithoutCancel"); err != nil {
		t.Errorf("a standard library function was rejected: %v", err)
	}
}

// TestFlagDeriverGroups checks that -goroutine-deriver splits its groups at
// commas, and keeps the functions of a group joined by +.
func TestFlagDeriverGroups(t *testing.T) {
	t.Parallel()
	a := goroutinectx.AnalyzerWithFlags()
	if err := a.Flags.Set("goroutine-deriver", " "+analyzerNewrelicDeriver+" ,, "+analyzerApmDeriver+" "); err != nil {
		t.Fatal(err)
	}
	if got, want := a.Flags.Lookup("goroutine-deriver").Value.String(), analyzerNewrelicDeriver+","+analyzerApmDeriver; got != want {
		t.Errorf("-goroutine-deriver holds %q, want %q", got, want)
	}
	analysistest.Run(t, analysistest.TestData(), a, "goroutinederivemixed")
}

// TestFlagListsSplitAtCommas checks that -external-spawner and
// -context-carriers split at commas and drop the blank parts, so the error
// for an item that holds a comma, or a blank one, never comes from a flag.
func TestFlagListsSplitAtCommas(t *testing.T) {
	t.Parallel()
	a := goroutinectx.AnalyzerWithFlags()
	for flag, want := range map[string]string{
		"external-spawner": "example.com/pool.Run,example.com/pool.Pool.Go",
		"context-carriers": "example.com/web.Context,example.com/cli.Context",
	} {
		parts := strings.Split(want, ",")
		if err := a.Flags.Set(flag, " ,"+parts[0]+" ,, "+parts[1]+", "); err != nil {
			t.Fatalf("-%s: %v", flag, err)
		}
		if got := a.Flags.Lookup(flag).Value.String(); got != want {
			t.Errorf("-%s holds %q, want %q", flag, got, want)
		}
	}
}

// TestFlagRejectsEmptyFunction checks that -goroutine-deriver rejects a
// group with an empty function joined by +, and keeps its value.
func TestFlagRejectsEmptyFunction(t *testing.T) {
	t.Parallel()
	a := goroutinectx.AnalyzerWithFlags()
	if err := a.Flags.Set("goroutine-deriver", analyzerApmDeriver+"+"); err == nil || !strings.Contains(err.Error(), "empty") {
		t.Errorf("got error %v, want one about an empty function", err)
	}
	if got := a.Flags.Lookup("goroutine-deriver").Value.String(); got != "" {
		t.Errorf("-goroutine-deriver holds %q after a rejected value", got)
	}
}

// TestResolveFanOutIsBounded checks that resolving a struct field copied
// from another variable on each of many branches, a few levels deep, takes
// time linear in the code, not exponential. Six levels took about 100s
// before the resolution remembered the stores it had resolved and kept each
// value once.
func TestResolveFanOutIsBounded(t *testing.T) {
	const levels, branches = 6, 31
	var src strings.Builder
	src.WriteString("package fanout\n\nimport \"context\"\n\ntype holder struct{ fn func() }\n\n")
	src.WriteString("func f(ctx context.Context, n int) {\n\tvar v0 holder\n\tv0.fn = func() {}\n\t_ = v0.fn\n")
	for i := 1; i <= levels; i++ {
		fmt.Fprintf(&src, "\tvar v%d holder\n\tswitch n {\n", i)
		for c := range branches {
			fmt.Fprintf(&src, "\tcase %d:\n\t\tv%d = v%d\n", c, i, i-1)
		}
		fmt.Fprintf(&src, "\t}\n\t_ = v%d.fn\n", i)
	}
	fmt.Fprintf(&src, "\tgo v%d.fn() // want `goroutine does not propagate context \"ctx\"`\n}\n", levels)

	dir := t.TempDir()
	pkg := filepath.Join(dir, "src", "fanout")
	if err := os.MkdirAll(pkg, 0o755); err != nil {
		t.Fatal(err)
	}
	if err := os.WriteFile(filepath.Join(pkg, "fanout.go"), []byte(src.String()), 0o644); err != nil {
		t.Fatal(err)
	}

	t.Parallel()
	start := time.Now()
	analysistest.Run(t, dir, goroutinectx.Analyzer, "fanout")
	if elapsed := time.Since(start); elapsed > 30*time.Second {
		t.Errorf("analysis took %v, want well under 30s", elapsed)
	}
}

// TestFlagsPrintDefaults checks that the flags print their defaults, which
// asks each flag value for the text of its zero value.
func TestFlagsPrintDefaults(t *testing.T) {
	t.Parallel()
	a := goroutinectx.AnalyzerWithFlags()
	var buf strings.Builder
	a.Flags.SetOutput(&buf)
	a.Flags.PrintDefaults()
	for _, name := range []string{"goroutine-deriver", "external-spawner", "context-carriers"} {
		if !strings.Contains(buf.String(), "-"+name) {
			t.Errorf("defaults do not list -%s:\n%s", name, buf.String())
		}
	}
}
