#!/usr/bin/env bash
# run.sh — compile and run all firmware host unit tests.
# No Zephyr SDK required; uses the host cc (gcc/clang).
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
cd "$SCRIPT_DIR"

CC="${CC:-cc}"
CFLAGS="-std=c11 -Wall -Wextra -g -fsanitize=address,undefined"

echo "============================================"
echo " Compiling and running host firmware tests"
echo " Compiler: $CC"
echo "============================================"
echo ""

overall_passed=0
overall_failed=0
all_ok=true

run_test() {
    local src="$1"
    local name
    name="$(basename "$src" .c)"
    local bin="./build_${name}"

    echo ">>> Building $src ..."
    $CC $CFLAGS -o "$bin" "$src" -lm

    echo ">>> Running $name ..."
    if "$bin"; then
        echo ""
        overall_passed=$((overall_passed + 1))
    else
        echo ""
        echo "!!! $name FAILED"
        overall_failed=$((overall_failed + 1))
        all_ok=false
    fi

    rm -f "$bin"
    echo "---"
    echo ""
}

run_test test_battery.c
run_test test_storage_flush.c

echo "============================================"
echo " TOTAL: passed=$overall_passed  failed=$overall_failed"
echo "============================================"

if $all_ok; then
    echo " ALL TESTS PASSED"
    exit 0
else
    echo " SOME TESTS FAILED"
    exit 1
fi
