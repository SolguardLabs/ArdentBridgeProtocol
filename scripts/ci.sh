#!/usr/bin/env bash
set -euo pipefail

run_forge() {
  if command -v forge >/dev/null 2>&1; then
    forge "$@"
    return
  fi
  if command -v forge.exe >/dev/null 2>&1 && forge.exe --version >/dev/null 2>&1; then
    forge.exe "$@"
    return
  fi
  if command -v powershell.exe >/dev/null 2>&1 && command -v wslpath >/dev/null 2>&1; then
    local win_pwd
    win_pwd="$(wslpath -w "$PWD")"
    powershell.exe -NoProfile -ExecutionPolicy Bypass -Command \
      'Set-Location -LiteralPath $args[0]; $forgeArgs = if ($args.Length -gt 1) { $args[1..($args.Length - 1)] } else { @() }; & forge @forgeArgs; exit $LASTEXITCODE' \
      "$win_pwd" "$@"
    return
  fi
  printf '%s\n' "forge executable not found" >&2
  return 127
}

run_forge fmt --check
run_forge build
run_forge test
