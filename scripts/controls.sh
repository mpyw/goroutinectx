#!/usr/bin/env bash
# Seeds known bugs one at a time and requires a check to catch each one.
# A check that still passes with its bug seeded proves nothing.
#
# A bug is never written to the checkout. The edited copy reaches the go
# command through -overlay, set in GOFLAGS so that the go commands the tests
# start see it too. So the controls run in parallel.
#
# Outcomes:
#   caught        the check failed with the bug
#   MISSED        the check passed with the bug
#   open          the check passed, as an open_control says it does today
#   STALE         an open_control is caught now, so make it a control
#   INCONCLUSIVE  the bug no longer applies, or the check timed out
#   BROKEN        the check fails without the bug, or the bug doesn't compile
#
# Only "caught" and "open" pass.
#
# CI runs this. A local run fills the Go build cache, as each control builds the
# code with its bug.
#
# The controls whose name starts with "lean" need GOROUTINECTX_LEAN_MODEL, the
# built proof/.lake/build/bin/gctxmodel, and are left out without it. With it,
# only they run.
#
# CONTROLS_FILTER  a regular expression on the names of the controls to run
# CONTROLS_JOBS    how many run at once (default: half of the CPUs)

set -uo pipefail
cd "$(dirname "$0")/.."

filter=${CONTROLS_FILTER:-}
cpus=$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 2)
jobs_max=${CONTROLS_JOBS:-$(((cpus + 1) / 2))}
if ! [[ $jobs_max =~ ^[1-9][0-9]*$ ]]; then
    echo "CONTROLS_JOBS is $jobs_max, not a positive number" >&2
    exit 2
fi

# A property test must draw the same inputs each time, or a control passes or
# fails by luck. Shrinking a failure only costs time here.
export RAPID_SEED=1 RAPID_CHECKS=1000 RAPID_NOFAILFILE=1 RAPID_SHRINKTIME=0s

work=$(mktemp -d)
trap 'rm -rf -- "$work"' EXIT
trap 'kill $(jobs -p) 2>/dev/null; wait; exit 130' INT TERM

place=0
baselined=""

# control <name> <file> <perl substitution> <command that must fail>
control() { start caught "$@"; }

# open_control <what will catch it> <name> <file> <perl substitution> <command>
#
# A bug that no check catches yet. It fails once the command catches the bug,
# so that it is made a control.
open_control() {
    local until="$1" name="$2"
    shift 2
    start open "$name [$until]" "$@"
}

start() {
    local want="$1" name="$2"
    if [ -n "$filter" ] && ! [[ $name =~ $filter ]]; then
        return
    fi
    if [[ $name == lean* ]]; then
        [ -n "${GOROUTINECTX_LEAN_MODEL:-}" ] || return
    elif [ -n "${GOROUTINECTX_LEAN_MODEL:-}" ]; then
        return
    fi
    place=$((place + 1))
    # A command that fails on the unmodified tree would catch every bug.
    local command="${*:5}"
    if ! grep -qxF -- "$command" <<<"$baselined"; then
        if ! "${@:5}" >"$work/baseline.log" 2>&1; then
            echo "BROKEN $name: the check fails with no bug seeded" | tee "$work/$place"
            tail -20 "$work/baseline.log"
            return
        fi
        baselined+="$command"$'\n'
    fi
    while [ "$(jobs -rp | wc -l)" -ge "$jobs_max" ]; do
        sleep 0.2
    done
    run "$@" >"$work/$place" 2>&1 && cat "$work/$place" &
}

run() {
    local want="$1" name="$2" file="$3" subst="$4"
    shift 4
    local dir copy
    dir=$(mktemp -d "$work/overlay.XXXXXX")
    copy="$dir/$(basename "$file")"
    cp "$file" "$copy"
    perl -0pi -e "$subst" "$copy"
    if cmp -s "$file" "$copy"; then
        echo "INCONCLUSIVE $name: the bug no longer applies to $file"
        return
    fi
    local build
    if [[ $file == *.lean ]]; then
        # The model is built with the bug in a copy of proof/.
        cp -R proof "$dir/proof"
        cp "$copy" "$dir/$file"
        export GOROUTINECTX_LEAN_MODEL="$dir/proof/.lake/build/bin/gctxmodel"
        # lake is run from there, as elan reads lean-toolchain from the
        # working directory.
        build=(bash -c 'cd "$1" && lake build gctxmodel' build "$dir/proof")
    else
        printf '{"Replace":{"%s":"%s"}}\n' "$PWD/$file" "$copy" >"$dir/overlay.json"
        export GOFLAGS="${GOFLAGS:+$GOFLAGS }-overlay=$dir/overlay.json"
        build=(go build "./$(dirname "$file")")
    fi
    if ! "${build[@]}" >"$dir/log" 2>&1; then
        echo "BROKEN $name: the code doesn't compile with the bug"
        cat "$dir/log"
    elif "$@" >"$dir/log" 2>&1; then
        if [ "$want" = open ]; then echo "open $name"; else echo "MISSED $name"; fi
    elif grep -q 'test timed out after' "$dir/log"; then
        echo "INCONCLUSIVE $name: the check timed out"
    elif ! grep -q -e '--- FAIL' "$dir/log"; then
        echo "BROKEN $name: the check failed with no failing test"
        tail -20 "$dir/log"
    elif [ "$want" = open ]; then
        echo "STALE $name: it is caught now, so make it a control"
    else
        echo "caught $name"
    fi
}

fixtures=(go test -count=1 -timeout 10m -run '^TestAnalyzer$' .)
unit=(go test -count=1 -timeout 10m ./internal/flow)
lean=(go test -tags leanmodel -count=1 -timeout 10m -run "MatchesLean$" ./internal/flow)
rewrites=(go test -count=1 -timeout 10m -run '^TestMetamorphic' .)
oracle=(go test -count=1 -timeout 10m -run '^TestOracle' .)
properties=(go test -count=1 -timeout 10m -run "Runs$|Leaves$|NewOneFinds$|OnGraphs$|OnEveryCall$" ./internal/flow)

resolve=internal/flow/resolve.go
waiter=internal/flow/waiter.go
judge=internal/flow/judge.go
closure=internal/flow/closure.go
runs=internal/flow/run.go
spawned=internal/checkers/spawned.go

# Which stores a load reads.
control "a scan does not stop where the variable is made (#147)" $resolve \
    's/if b\.Instrs\[i\] == origin \{/if false {/' \
    "${fixtures[@]}"
control "a store does not end the path behind it (#146)" $resolve \
    's/(stored = resolvedAppendNew\(stored, st\.Val\)\n\t\t\}\n\t\treturn) ok && st\.Addr == a/$1 false/' \
    "${fixtures[@]}"
control "a write to a part hides nothing of the whole" $resolve \
    's/partial = partial \|\| part/_ = part/' \
    "${unit[@]}"
control "a closure run at once reads the stores after it (#272)" $resolve \
    's/inRun && atOnce \{/inRun \&\& atOnce \&\& false {/' \
    "${fixtures[@]}"

# The memory of a Flow.
control "a source list cut by the bound is remembered" $resolve \
    's/(if w\.f\.cuts) == (cuts \{\n\t+w\.f\.sources)/$1 >= $2/' \
    "${unit[@]}"
control "a part cut by the bound is remembered" $resolve \
    's/(if w\.f\.cuts) == (cuts \{\n\t\tw\.f\.parts)/$1 >= $2/' \
    "${unit[@]}"
control "a part is resolved again for each store that leads to it (#169)" $resolve \
    's/w\.f\.parts\[key\]; ok \{/w.f.parts[key]; ok \&\& false {/' \
    "${unit[@]}"
control "a closure verdict cut by the bound is remembered" $closure \
    's/if free && f\.cuts == cuts/if free \&\& f.cuts >= cuts/' \
    "${unit[@]}"
control "a closure verdict that depends on one still being judged is remembered" $closure \
    's/if f\.closureLow >= depth \{/if true {/' \
    "${unit[@]}"
control "a closure verdict found inside a factory is remembered" $closure \
    's/free := !closureFactoriesCalled\(f\)/free := true/' \
    "${unit[@]}"

# How verdicts combine.
control "a value judged again passes (#403)" $judge \
    's/done \{\n\t\treturn verdict/done \&\& verdict == Pass {\n\t\treturn verdict\n\t} else if done {\n\t\treturn Pass/' \
    "${fixtures[@]}"
control "a verdict that rests on an assumed one is kept (#408)" $judge \
    's/verdict == Fail \|\| !j\.stale/verdict == Fail || true/' \
    "${fixtures[@]}"
control "a verdict inside a factory is reused outside it" $judge \
    's/within: j\.within\}/within: nil}/' \
    "${unit[@]}"
control "a parameter of a followed factory passes" $judge \
    's/if len\(j\.f\.called\[s\.Value\.Parent\(\)\]\) == 0 \{/if true {/' \
    "${fixtures[@]}"

control "a value a captured variable held before counts (#405)" $resolve \
    's/if !resolvedScanFromClosure\(at, a, take\) \{/if true {/' \
    "${fixtures[@]}"
control "a value the variable of a func argument holds later counts (#405)" $spawned \
    's/isFunc && !p\.e\.Kinds/isFunc \&\& false \&\& !p.e.Kinds/' \
    "${fixtures[@]}"

# What a function runs.
control "a call both deferred and direct is given as deferred only (#143)" $runs \
    's/key := runVisit\{fn, inDefer\}/key := runVisit{fn, false}/' \
    "${fixtures[@]}"
control "the body of a range over a function is not walked (#196)" $runs \
    's/!r\.walk\(runRangeBody\(&v\.Call\), inDefer\)/false/' \
    "${fixtures[@]}"

# How many sends a channel may get.
control "the sends of alternatives at one site are added up (#298)" $waiter \
    's/alternatives\[site\] = max\(alternatives\[site\], n\)/alternatives[site] += n/' \
    "${fixtures[@]}"
control "the sends of sites that exclude each other are added up (#350)" $waiter \
    's/first\[fn\] = max\(first\[fn\], chain\(site\)\)/first[fn] += alternatives[site]/' \
    "${fixtures[@]}"
control "only the site with the most sends counts" $waiter \
    's/most\[site\] = alternatives\[site\] \+ next/most[site] = max(alternatives[site], next)/' \
    "${fixtures[@]}"
control "sites that both run are taken as alternatives (#355)" $waiter \
    's/return other == site \|\| .*/return true/' \
    "${fixtures[@]}"
control "a call given a closure runs it once (#255)" $waiter \
    's/return fn != nil && (slices\.ContainsFunc\(waiterOnceSpawns)/return fn == nil || true || $1/' \
    "${fixtures[@]}"
control "a loop is looked for by dominators only (#365)" $waiter \
    's/slices\.ContainsFunc\(fn\.Blocks, waiterInLoop\)/slices.ContainsFunc(fn.Blocks, func(b *ssa.BasicBlock) bool {\n\t\treturn slices.ContainsFunc(b.Succs, func(s *ssa.BasicBlock) bool { return s.Dominates(b) })\n\t})/' \
    "${fixtures[@]}"
control "a channel variable that may be unset passes (#364)" $waiter \
    's/ \|\| resolvedMayBeUnset\(f, ch\)//' \
    "${fixtures[@]}"

# Fresh contexts.
control "a call given a container never writes a context into it (#357)" $closure \
    's/if c\.IsInvoke\(\) \{\n\t\t\treturn false/if true {\n\t\t\treturn true/' \
    "${fixtures[@]}"

# The property tests of internal/flow must see these with no fixture written
# for the bug.
control "property: a scan does not stop where the variable is made" $resolve \
    's/if b\.Instrs\[i\] == origin \{/if false {/' \
    "${properties[@]}"
control "property: a store does not end the path behind it" $resolve \
    's/(stored = resolvedAppendNew\(stored, st\.Val\)\n\t\t\}\n\t\treturn) ok && st\.Addr == a/$1 false/' \
    "${properties[@]}"
control "property: a load does not go back into the end of its own block" $resolve \
    's/visited := make\(map\[\*ssa\.BasicBlock\]bool\)\n(\tvar scan func\(b \*ssa\.BasicBlock, end int\))/visited := map[*ssa.BasicBlock]bool{at.Block(): true}\n$1/' \
    "${properties[@]}"
control "property: a partial write is taken as none" $resolve \
    's/, len\(q\) > len\(p\)$/, false/m' \
    "${properties[@]}"
control "property: the sends of sites that exclude each other are added up" $waiter \
    's/first\[fn\] = max\(first\[fn\], chain\(site\)\)/first[fn] += alternatives[site]/' \
    "${properties[@]}"
control "property: sites that both run are taken as alternatives" $waiter \
    's/return other == site \|\| .*/return true/' \
    "${properties[@]}"
control "property: a closure verdict that depends on one still being judged is remembered" $closure \
    's/if f\.closureLow >= depth \{/if true {/' \
    "${properties[@]}"
control "property: a closure verdict found inside a factory is remembered" $closure \
    's/free := !closureFactoriesCalled\(f\)/free := true/' \
    "${properties[@]}"
control "property: a deriver called in defer counts at the start" $closure \
    's/\(includeDefer \|\| !call\.inDefer\) && //' \
    "${properties[@]}"
control "property: a group of derivers needs only its last" $closure \
    's/range andGroup \{\n(\t\tmatches := func)/range andGroup[len(andGroup)-1:] {\n$1/' \
    "${properties[@]}"
control "property: a value judged again passes" $judge \
    's/done \{\n\t\treturn verdict/done \&\& verdict == Pass {\n\t\treturn verdict\n\t} else if done {\n\t\treturn Pass/' \
    "${properties[@]}"
control "property: a verdict that rests on an assumed one is kept" $judge \
    's/verdict == Fail \|\| !j\.stale/verdict == Fail || true/' \
    "${properties[@]}"

# So must the tests on generated programs.
control "rewrites: a value judged again passes (#403)" $judge \
    's/done \{\n\t\treturn verdict/done \&\& verdict == Pass {\n\t\treturn verdict\n\t} else if done {\n\t\treturn Pass/' \
    "${rewrites[@]}"
control "rewrites: a store does not end the path behind it" $resolve \
    's/(stored = resolvedAppendNew\(stored, st\.Val\)\n\t\t\}\n\t\treturn) ok && st\.Addr == a/$1 false/' \
    "${rewrites[@]}"
control "oracle: a parameter of a followed factory passes" $judge \
    's/if len\(j\.f\.called\[s\.Value\.Parent\(\)\]\) == 0 \{/if true {/' \
    "${oracle[@]}"
control "oracle: a func given to a factory does not count" $judge \
    's/decorated := j\.decorated\(call\)/decorated := Fail/' \
    "${oracle[@]}"
control "oracle: a value a captured variable held before counts (#405)" $resolve \
    's/if !resolvedScanFromClosure\(at, a, take\) \{/if true {/' \
    "${oracle[@]}"
control "oracle: a value the variable of a func argument holds later counts (#405)" $spawned \
    's/isFunc && !p\.e\.Kinds/isFunc \&\& false \&\& !p.e.Kinds/' \
    "${oracle[@]}"
control "oracle: only the site with the most sends counts" $waiter \
    's/most\[site\] = alternatives\[site\] \+ next/most[site] = max(alternatives[site], next)/' \
    "${oracle[@]}"
control "oracle: sites that both run are taken as alternatives" $waiter \
    's/return other == site \|\| .*/return true/' \
    "${oracle[@]}"

# A bug on either side of the differential tests must show.
control "lean: a closure verdict that depends on one still being judged is remembered" $closure \
    's/if f\.closureLow >= depth \{/if true {/' \
    "${lean[@]}"
control "lean: a closure seen before in the question is taken as judged" $closure \
    's/(!ok \|\| captures \|\| !free \{\n\t\t\tf\.closureLow) = 0/$1 = f.closureLow/' \
    "${lean[@]}"
control "lean: a closure verdict found inside a factory is remembered" $closure \
    's/free := !closureFactoriesCalled\(f\)/free := true/' \
    "${lean[@]}"
control "lean: a value judged again passes" $judge \
    's/done \{\n\t\treturn verdict/done \&\& verdict == Pass {\n\t\treturn verdict\n\t} else if done {\n\t\treturn Pass/' \
    "${lean[@]}"
control "lean: a verdict that rests on an assumed one is kept" $judge \
    's/verdict == Fail \|\| !j\.stale/verdict == Fail || true/' \
    "${lean[@]}"
control "lean model: a value judged again passes" proof/GoroutineCtx/Judge/Model.lean \
    's/if rule\.own then r else 2/2/' \
    "${lean[@]}"
control "lean model: no round is stale" proof/GoroutineCtx/Judge/Model.lean \
    's/r\.2\.stale \|\| \(decide/r.2.stale \&\& (decide/' \
    "${lean[@]}"
control "lean model: a closure on the stack cuts at nothing" proof/GoroutineCtx/Closure/Model.lean \
    's/low := min s\.low d/low := s.low/' \
    "${lean[@]}"
control "lean model: a closure seen before cuts at nothing" proof/GoroutineCtx/Closure/Model.lean \
    's/\{ s with low := 0 \}/s/' \
    "${lean[@]}"
control "lean model: a parameter passes inside its factory" proof/GoroutineCtx/Closure/Model.lean \
    's/\(!m\.contains f, s\)/(true || m.contains f, s)/' \
    "${lean[@]}"

wait
if [ "$place" -eq 0 ]; then
    echo "no control matches CONTROLS_FILTER=$filter" >&2
    exit 2
fi
echo
echo "===== $place controls ====="
bad=0
for ((p = 1; p <= place; p++)); do
    if ! grep -qE '^(caught|open) ' "$work/$p" 2>/dev/null; then
        bad=$((bad + 1))
        cat "$work/$p" 2>/dev/null || echo "BROKEN control $p: it wrote no outcome"
    fi
done
echo "$((place - bad)) pass, $bad fail"
[ "$bad" -eq 0 ]
