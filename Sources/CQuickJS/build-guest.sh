#!/bin/sh
# Rebuild the bundled WASM guest; no native QuickJS target may be linked into Ito.
set -eu
: "${WASI_SDK_PATH:?Set WASI_SDK_PATH to wasi-sdk-29.0-arm64-macos}"
test "$(head -n 1 "$WASI_SDK_PATH/VERSION")" = "29.0"
grep -qx 'llvm: 222fc11f2b8f' "$WASI_SDK_PATH/VERSION"
grep -qx 'wasi-libc: ac020b86fd44' "$WASI_SDK_PATH/VERSION"
cd "$(dirname "$0")"
"$WASI_SDK_PATH/bin/clang" --sysroot="$WASI_SDK_PATH/share/wasi-sysroot" \
  -O2 -DNDEBUG -D_GNU_SOURCE -mcpu=mvp -mexec-model=reactor \
  -Wl,--initial-memory=2097152 -Wl,--max-memory=67108864 \
  -Wl,-z,stack-size=524288 -Wl,--strip-all \
  -Wl,--wrap=__wasi_fd_close -Wl,--wrap=__wasi_fd_seek \
  -Wl,--wrap=__wasi_fd_write -Wl,--wrap=__wasi_random_get \
  -Wl,--wrap=__wasi_clock_time_get \
  -Wl,--export=ito_alloc -Wl,--export=ito_evaluate \
  -Wl,--export=ito_output_pointer -Wl,--export=ito_output_length \
  quickjs.c dtoa.c libregexp.c libunicode.c ito-guest.c ito-libc-traps.c \
  -lm -o ../ito-runner/Resources/QuickJS.wasm
node - ../ito-runner/Resources/QuickJS.wasm <<'JS'
const fs = require('node:fs');
const assert = require('node:assert/strict');
const module = new WebAssembly.Module(fs.readFileSync(process.argv[2]));
assert.deepEqual(WebAssembly.Module.imports(module), [
  { module: 'ito_control', name: 'poll', kind: 'function' }
]);
JS
