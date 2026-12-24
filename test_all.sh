#!/usr/bin/env bash

set -o pipefail

# Colors
RED='\033[0;31m'
GREEN='\033[0;32m'
NC='\033[0m' # No Color

# Track results
declare -a failed_tests=()

run_test() {
    local name="$1"
    shift

    echo "=== $name ==="
    "$@"
    local status=$?
    if [ $status -eq 0 ]; then
        echo -e "${GREEN}[$name] OK${NC}"
    else
        echo -e "${RED}[$name] FAILED${NC}"
        failed_tests+=("$name")
    fi
    return $status
}

echo ""

run_test "analyzer" \
    go test -v ./...

run_test "golden" \
    env GOROUTINECTX_GOLDEN=1 go test -count=1 -run TestGolden ./cmd/goroutinectx

run_test "property" \
    env RAPID_CHECKS=1000 go test -count=1 . ./internal/flow

# The controls are left to CI, as each builds the code with its bug.
if command -v lake >/dev/null; then
    run_test "proof" \
        ./proof/verify.sh

    run_test "lean model" \
        env GOROUTINECTX_LEAN_MODEL="$PWD/proof/.lake/build/bin/gctxmodel" \
        go test -tags leanmodel -count=1 -run 'MatchesLean$' ./internal/flow
else
    echo "lake is not installed: the proofs are not checked"
fi

run_test "lint" \
    golangci-lint run ./...

# Summary
echo ""
echo "===== Summary ====="
if [ ${#failed_tests[@]} -eq 0 ]; then
    echo -e "${GREEN}All tests passed!${NC}"
    exit 0
else
    echo -e "${RED}Failed tests:${NC}"
    for test in "${failed_tests[@]}"; do
        echo -e "  ${RED}- $test${NC}"
    done
    exit 1
fi
