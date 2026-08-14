#!/usr/bin/env bash
set -euo pipefail

bash scripts/bootstrap.sh
"${FORGE_BIN:-forge}" test "$@"
