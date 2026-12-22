#!/bin/sh
# Compiles and runs the standalone keybinding checks.
set -eu
cd "$(dirname "$0")/.."
OUT=$(mktemp -d)
trap 'rm -rf "$OUT"' EXIT
swiftc Keybindings.swift tests/keybindings_test.swift -o "$OUT/keybindings_test"
"$OUT/keybindings_test"
