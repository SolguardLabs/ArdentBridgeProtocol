#!/usr/bin/env bash
set -euo pipefail

bash scripts/bootstrap.sh
FORGE="${FORGE_BIN:-forge}"
"$FORGE" fmt --check
"$FORGE" build --sizes
FOUNDRY_PROFILE=ci "$FORGE" test -vvv
