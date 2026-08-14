#!/usr/bin/env bash
set -euo pipefail

if [[ -f lib/forge-std/src/Test.sol && -f lib/forge-std/src/Script.sol ]]; then
  exit 0
fi

git submodule update --init --recursive --depth 1
test -f lib/forge-std/src/Test.sol
test -f lib/forge-std/src/Script.sol
