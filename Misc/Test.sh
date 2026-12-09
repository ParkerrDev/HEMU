#!/bin/sh
set -eu
cd "$(dirname "$0")/.."
if [ "$#" -eq 1 ] && [ "$1" = --lines ]; then
  exec python3 Misc/LineCount.py
fi
export HEMU_ROOT="$PWD"
exec node holyc-wasm/Apps/HEMU/Kernel/Test/Chk.mjs "$@"
