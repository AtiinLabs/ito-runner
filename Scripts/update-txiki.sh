#!/usr/bin/env bash
# Reproduces Vendor/txiki (the txiki.js runtime behind js_runtime_v1) from upstream.
#
#   Scripts/update-txiki.sh [--work DIR] [--keep]
#
# 1. clones upstream txiki.js at the pinned commit (plus the three submodules the build uses),
# 2. applies Scripts/txiki/patches/*.patch (Ito embedding profile: no CLI, no native HTTP client,
#    no process/socket/worker/wasm/sqlite modules, confined fs, host network bridge),
# 3. regenerates the two JavaScript bundles the patches change (needs node, pnpm, cmake, Xcode clang),
# 4. copies the part the SwiftPM targets build into Vendor/txiki and writes Sources/ito-runner/Resources/TXIKI-NOTICES.txt.
#
# To move to a newer upstream: change UPSTREAM_COMMIT, rerun, fix any patch that no longer applies
# (edit the work tree, then `git diff` the changed paths back into Scripts/txiki/patches), commit the result.
set -euo pipefail

UPSTREAM_URL="https://github.com/saghul/txiki.js.git"
UPSTREAM_COMMIT="f6108b332c2305e6c6e21b42531c81113af9d02b"   # 26.11.0
SUBMODULES=(deps/quickjs deps/libuv deps/mbedtls)

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
WORK="$ROOT/.txiki-work"
KEEP=0
while [ $# -gt 0 ]; do
  case "$1" in
    --work) WORK="$2"; shift 2 ;;
    --keep) KEEP=1; shift ;;
    *) echo "unknown argument $1" >&2; exit 2 ;;
  esac
done
export DEVELOPER_DIR="${DEVELOPER_DIR:-/Applications/Xcode-27.1.0.app/Contents/Developer}"

SRC="$WORK/txiki.js"
rm -rf "$SRC"
mkdir -p "$SRC"
git -C "$SRC" init -q
git -C "$SRC" remote add origin "$UPSTREAM_URL"
git -C "$SRC" fetch -q --depth 1 origin "$UPSTREAM_COMMIT"
git -C "$SRC" checkout -q FETCH_HEAD
git -C "$SRC" submodule update --init --depth 1 --recursive -- "${SUBMODULES[@]}"

for patch in "$ROOT"/Scripts/txiki/patches/*.patch; do
  echo "applying $(basename "$patch")"
  git -C "$SRC" apply --whitespace=nowarn "$patch"
done

# tjsc (the bytecode compiler) is built from the pinned quickjs; the bundles must match its version.
BUILD="$WORK/build"
cmake -S "$SRC" -B "$BUILD" -DCMAKE_BUILD_TYPE=Release -DTJS_ITO_EMBED=ON -DBUILD_WITH_FFI=OFF -DBUILD_WITH_WASM=OFF \
  -DBUILD_WITH_SQLITE=OFF -DBUILD_WITH_MIMALLOC=OFF -DCMAKE_OSX_ARCHITECTURES=arm64 >/dev/null
cmake --build "$BUILD" --target tjsc -j8 >/dev/null
(
  cd "$SRC"
  pnpm install --frozen-lockfile --ignore-scripts >/dev/null
  mkdir -p src/bundles/js/core
  common=(--bundle --external:'tjs:*' --minify --keep-names --target=esnext --platform=neutral --format=esm --main-fields=main,module)
  pnpm exec esbuild src/js/polyfills/index.js "${common[@]}" --outfile=src/bundles/js/core/polyfills.js
  pnpm exec esbuild src/js/core/index.js "${common[@]}" --outfile=src/bundles/js/core/core.js
  "$BUILD/tjsc" -m -s -o src/bundles/c/core/polyfills.c -n "tjs:internal/polyfills" -p tjs__ src/bundles/js/core/polyfills.js
  "$BUILD/tjsc" -m -s -o src/bundles/c/core/core.c -n "tjs:internal/bootstrap" -p tjs__ src/bundles/js/core/core.js
)

python3 "$ROOT/Scripts/txiki/assemble.py" "$SRC" "$ROOT/Vendor/txiki" "$ROOT/Sources/ito-runner/Resources/TXIKI-NOTICES.txt"

[ "$KEEP" = 1 ] || rm -rf "$WORK"
echo "Vendor/txiki regenerated from txiki.js $UPSTREAM_COMMIT"
