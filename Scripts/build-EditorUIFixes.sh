#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
bin="${LLVM_MINGW_BIN:-$HOME/Developer/llvm-mingw/bin}"
mkdir -p build/windows/x86_64
for module in EditorUIFixes EditorPerformance EditorLoader editorurcfix; do
    "$bin/x86_64-w64-mingw32-clang" -Wall -Wextra -Werror -O2 -shared "Sources/Windows/$module.c" -lgdi32 -lcomctl32 -lws2_32 -o "build/windows/x86_64/$module.dll"
    for arch in aarch64 arm64ec; do
        "$bin/$arch-w64-mingw32-clang" -Wall -Wextra -Werror -O2 -c Sources/Windows/${module}.c -o "build/windows/${module}-$arch.o"
    done
    "$bin/aarch64-w64-mingw32-clang" -marm64x -shared build/windows/${module}-{aarch64,arm64ec}.o -lgdi32 -lcomctl32 -lws2_32 -o build/windows/${module}.dll
done
