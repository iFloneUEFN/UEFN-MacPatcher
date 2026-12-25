#!/usr/bin/env bash
set -euo pipefail
ROOT="$(cd "$(dirname "$0")/.." && pwd)"
TOOLCHAIN="${LLVM_MINGW_BIN:-$HOME/Developer/llvm-mingw/bin}"
OUT="$ROOT/build/windows"
mkdir -p "$OUT"
cd "$ROOT/Sources/Windows"
"$TOOLCHAIN/aarch64-w64-mingw32-clang" -Wall -c EditorBridge.c -o "$OUT/arm64.o"
"$TOOLCHAIN/arm64ec-w64-mingw32-clang" -Wall -c EditorBridge.c -o "$OUT/ec.o"
"$TOOLCHAIN/aarch64-w64-mingw32-clang" -marm64x -shared "$OUT/arm64.o" "$OUT/ec.o" -lole32 -lshell32 -luuid -o "$OUT/EditorBridge.dll"
echo "Built $OUT/EditorBridge.dll"
