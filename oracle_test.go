package goroutinectx_test

import (
	"encoding/json"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"testing"

	"pgregory.net/rapid"

	"github.com/mpyw/goroutinectx/internal/progen"
)

// oracleSite is what the goroutines started at one go statement did, as
// testdata/oracle/main.go.txt counts them.
type oracleSite struct {
	Ran, Idle, Endless, Sent, Blocked int
}

// oracleFunction is what one generated function did.
type oracleFunction struct {
	Sites map[string]oracleSite
	// Complete is whether every path was taken.
	Complete bool
}

// oracleRun builds and runs funcs, and gives what each did. The program
// imports only the standard library, and reads and writes nothing but its
// output.
func oracleRun(t *testing.T, funcs []progen.Func) map[string]oracleFunction {
	t.Helper()
	dir := t.TempDir()
	harness, err := os.ReadFile(filepath.Join("testdata", "oracle", "main.go.txt"))
	if err != nil {
		t.Fatal(err)
	}
	var table strings.Builder
	table.WriteString("package main\n\nimport \"context\"\n\nvar functions = map[string]func(context.Context){\n")
	for _, f := range funcs {
		fmt.Fprintf(&table, "\t%q: %s,\n", f.Name, f.Name)
	}
	table.WriteString("}\n")
	for name, text := range map[string]string{
		"go.mod":       "module example.com/oracle\n\ngo 1.27.0\n",
		"main.go":      string(harness),
		"functions.go": progen.Write("main", progen.Run, funcs...).Text,
		"table.go":     table.String(),
	} {
		if err := os.WriteFile(filepath.Join(dir, name), []byte(text), 0o644); err != nil {
			t.Fatal(err)
		}
	}
	cmd := exec.Command("go", "run", ".")
	cmd.Dir = dir
	cmd.Env = append(os.Environ(), "GOFLAGS=", "GOWORK=off", "GOPROXY=off")
	cmd.Stderr = os.Stderr
	out, err := cmd.Output()
	if err != nil {
		t.Fatal(err)
	}
	var results map[string]oracleFunction
	if err := json.Unmarshal(out, &results); err != nil {
		t.Fatal(err)
	}
	return results
}

// oracleFuncs draws n functions from fixed seeds.
func oracleFuncs(n int, body func(*rapid.T) []progen.Stmt, buffered bool) []progen.Func {
	gen := rapid.Custom(func(t *rapid.T) progen.Func {
		f := progen.Func{Body: body(t)}
		if buffered {
			f.Buffer = rapid.IntRange(1, 3).Draw(t, "buffer")
		}
		return f
	})
	funcs := make([]progen.Func, n)
	for seed := range funcs {
		funcs[seed] = gen.Example(seed)
		funcs[seed].Name = fmt.Sprintf("f%d", seed)
	}
	return funcs
}

// oracleSites analyzes and runs funcs, and calls check for each site that some
// run reaches.
func oracleSites(t *testing.T, funcs []progen.Func, check func(f progen.Func, name string, s oracleSite, reported, complete bool)) {
	t.Helper()
	reported := newMetamorphicAnalyzer(t).reported(t, progen.Write("p", progen.Analyze, funcs...))
	results := oracleRun(t, funcs)
	for _, f := range funcs {
		result := results[f.Name]
		for name, s := range result.Sites {
			check(f, name, s, reported[name], result.Complete)
		}
	}
}

func oracleText(f progen.Func) string {
	return metamorphicBody(progen.Write("p", progen.Analyze, f))
}

// oracleFloor fails when fewer than floor sites were of a kind, as then a
// check had too little to check.
func oracleFloor(t *testing.T, kind string, n, floor int) {
	t.Helper()
	t.Logf("%d sites %s", n, kind)
	if n < floor {
		t.Errorf("%d sites %s, want at least %d", n, kind, floor)
	}
}

// TestOracleReports runs generated functions, and checks that a go statement
// is reported when no goroutine it starts uses ctx (#403, #405), and only when
// one of them does not. One that starts both kinds may pass: a variable that
// may hold a closure with ctx counts as ctx.
func TestOracleReports(t *testing.T) {
	t.Parallel()

	var idle, uses, settled, mixed int
	oracleSites(t, oracleFuncs(1500, progen.FollowedBody, false), func(f progen.Func, name string, s oracleSite, reported, complete bool) {
		switch {
		case !complete:
		case s.Idle == s.Ran:
			idle++
			if !reported {
				t.Errorf("%s is not reported, but none of its %d goroutines uses ctx\n%s", name, s.Ran, oracleText(f))
			}
		case s.Idle > 0:
			mixed++
		case s.Endless == 0:
			uses++
			// A closure is judged by what it may read from when it is made
			// on, which is more than it does read.
			if !progen.Settled(f.Body) {
				return
			}
			settled++
			if reported {
				t.Errorf("%s is reported, but each of its %d goroutines uses ctx\n%s", name, s.Ran, oracleText(f))
			}
		}
	})
	t.Logf("%d sites always use ctx", uses)
	oracleFloor(t, "never use ctx", idle, 1000)
	oracleFloor(t, "always use ctx, in a settled function", settled, 700)
	oracleFloor(t, "use ctx in some goroutines only", mixed, 30)
}

// TestOracleWaiters runs generated functions whose goroutines wait and then
// send, and checks that none that passes sends on the channel in a run where
// some send finds it full (#242, #298, #350).
func TestOracleWaiters(t *testing.T) {
	t.Parallel()

	var pass, full, strict int
	oracleSites(t, oracleFuncs(1500, progen.WaiterBody, true), func(f progen.Func, name string, s oracleSite, reported, complete bool) {
		switch {
		case s.Blocked > 0:
			full++
			if !reported {
				t.Errorf("%s is not reported, but the channel is full in %d of the %d runs it sends in\n%s", name, s.Blocked, s.Sent, oracleText(f))
			}
		case !reported:
			pass++
		case complete && s.Endless == 0:
			strict++
		}
	})
	t.Logf("%d sites are reported though no send finds the channel full", strict)
	oracleFloor(t, "pass", pass, 250)
	oracleFloor(t, "may find the channel full", full, 3000)
}
