#!/usr/bin/env sh
# MWQ_Coroutine IDE Pre-Build Hook (Lazarus / FPC on POSIX)
# Usage:
#   coro-prebuild.sh <src_dir> <out_dir> [extra MWQ.Coroutine.Compiler args...]
set -eu

if [ "$#" -lt 2 ]; then
  echo "Usage: coro-prebuild.sh <src_dir> <out_dir> [--map-dir <dir>] [-d<DEFINE>] [--emit-line] [--force] [--quiet]" >&2
  exit 2
fi

SRC_DIR="$1"
OUT_DIR="$2"
shift 2

SCRIPT_DIR="$(CDPATH= cd -- "$(dirname -- "$0")" && pwd)"
REPO_ROOT="$(CDPATH= cd -- "$SCRIPT_DIR/.." && pwd)"
COMP_DIR="$REPO_ROOT/compiler"
BIN_DIR="$COMP_DIR/bin"
LIB_DIR="$COMP_DIR/lib"
COMP_BIN="$BIN_DIR/MWQ.Coroutine.Compiler"

NEED_BUILD=0
if [ ! -x "$COMP_BIN" ]; then
  NEED_BUILD=1
else
  for f in "$COMP_DIR/MWQ.Coroutine.Compiler.dpr" "$COMP_DIR"/MWQ.Coro.*.pas; do
    if [ "$f" -nt "$COMP_BIN" ]; then
      NEED_BUILD=1
      break
    fi
  done
fi

if [ "$NEED_BUILD" -eq 1 ]; then
  mkdir -p "$BIN_DIR" "$LIB_DIR"
  FPC_BIN="${MWQ_CORO_BUILD_TOOL:-fpc}"
  echo "MWQ.Coroutine: bootstrapping compiler with $FPC_BIN..."
  "$FPC_BIN" -B -Mdelphi "-Fu$COMP_DIR" "-FU$LIB_DIR" "-FE$BIN_DIR" "$COMP_DIR/MWQ.Coroutine.Compiler.dpr"
fi

exec "$COMP_BIN" --scan "$SRC_DIR" --out-dir "$OUT_DIR" "$@"
