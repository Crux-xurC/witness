#!/usr/bin/env bash
# test/run.sh -- witness's tests. Not a Mix project (main.exs + Code.require_file), so each
# test/*_test.exs is a standalone `elixir` script that starts ExUnit itself. Run inside the dev shell
# (cowboy, erlexec on ERL_LIBS): nix develop -c test/run.sh
set -euo pipefail
cd "$(dirname "$0")/.."
status=0
for f in test/*_test.exs; do
  echo "=== $f ==="
  elixir "$f" || status=1
done
exit "$status"
