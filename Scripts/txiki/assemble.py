#!/usr/bin/env python3
"""Copies the part of a patched txiki.js work tree that the Ito build needs into Vendor/txiki.

Usage: assemble.py <work-tree> <output-dir> <notices-file>

Only files the SwiftPM targets compile or include are copied, plus the JavaScript sources the
two regenerated bundles come from, and every license text. See Scripts/update-txiki.sh.
"""
import os
import shutil
import sys

work, out, notices = sys.argv[1:4]

# libuv: the portable core plus the Darwin backend (the only platforms ito-runner builds for).
LIBUV_SRC = """alloc fs-common fs-poll idna inet net-common random strscpy strtok thread-common threadpool timer
uv-common uv-data-getter-setters version""".split()
LIBUV_UNIX = """async core dl fs getaddrinfo getnameinfo loop-watcher loop pipe poll process random-devurandom
signal stream tcp thread tty udp proctitle bsd-ifaddrs kqueue random-getentropy darwin-proctitle darwin
fsevents""".split()

# mbedTLS: only the crypto library (everest and p256-m are its curve backends).
MBEDTLS_CRYPTO = """aes aesni aesce aria asn1parse asn1write base64 bignum bignum_core bignum_mod bignum_mod_raw
block_cipher camellia ccm chacha20 chachapoly cipher cipher_wrap constant_time cmac ctr_drbg des dhm ecdh ecdsa
ecjpake ecp ecp_curves entropy entropy_poll error gcm hkdf hmac_drbg lmots lms md md5 memory_buffer_alloc nist_kw oid
padlock pem pk pk_ecc pk_wrap pkcs12 pkcs5 pkparse pkwrite platform platform_util poly1305 psa_crypto psa_crypto_aead
psa_crypto_cipher psa_crypto_client psa_crypto_driver_wrappers_no_static psa_crypto_ecp psa_crypto_ffdh
psa_crypto_hash psa_crypto_mac psa_crypto_pake psa_crypto_rsa psa_crypto_random psa_crypto_se
psa_crypto_slot_management psa_crypto_storage psa_its_file psa_util ripemd160 rsa rsa_alt_helpers sha1 sha256 sha512
sha3 threading timing version version_features""".split()

TJS_SRC = """builtins error eval mem modules tbuf text-coding timers utils version vm mod_channel mod_engine mod_fs
mod_hashing mod_os mod_miniz ed25519 webcrypto mod_sys url""".split()
BUNDLES = ["core/core.c", "core/polyfills.c", "internal/home.c", "internal/path.c", "stdlib/assert.c",
           "stdlib/getopts.c", "stdlib/hashing.c", "stdlib/ipaddr.c", "stdlib/path.c", "stdlib/utils.c", "stdlib/uuid.c"]
QUICKJS_SRC = ["quickjs.c", "libregexp.c", "libunicode.c", "dtoa.c"]

shutil.rmtree(out, ignore_errors=True)
copied = []


def put(rel, dest_rel=None):
    src = os.path.join(work, rel)
    dst = os.path.join(out, dest_rel or rel)
    os.makedirs(os.path.dirname(dst), exist_ok=True)
    shutil.copyfile(src, dst)
    copied.append(dest_rel or rel)


def put_tree(rel, accept=lambda name: True):
    for dirpath, _dirs, files in os.walk(os.path.join(work, rel)):
        for name in sorted(files):
            if accept(name):
                put(os.path.relpath(os.path.join(dirpath, name), work))


def headers(name):
    return name.endswith(".h")


# --- txiki.js itself
put("LICENSE")
put("package.json")
put("pnpm-lock.yaml")
for name in TJS_SRC:
    put(f"src/{name}.c")
for name in sorted(os.listdir(os.path.join(work, "src"))):
    if name.endswith(".h") or name == "version.h.in":
        put(f"src/{name}")
put("src/mbedtls_config.h", "deps/mbedtls/include/ito_mbedtls_config.h")
for name in BUNDLES:
    put(f"src/bundles/c/{name}")
put_tree("src/ito")
put_tree("src/js")

# --- quickjs-ng
put("deps/quickjs/LICENSE")
for name in QUICKJS_SRC:
    put(f"deps/quickjs/{name}")
for name in sorted(os.listdir(os.path.join(work, "deps/quickjs"))):
    if name.endswith(".h") and name != "quickjs-libc.h":
        put(f"deps/quickjs/{name}")

# --- libuv
for name in ("LICENSE", "LICENSE-extra", "AUTHORS"):
    put(f"deps/libuv/{name}")
put_tree("deps/libuv/include", headers)
for name in LIBUV_SRC:
    put(f"deps/libuv/src/{name}.c")
for name in sorted(os.listdir(os.path.join(work, "deps/libuv/src"))):
    if name.endswith(".h"):
        put(f"deps/libuv/src/{name}")
for name in LIBUV_UNIX:
    put(f"deps/libuv/src/unix/{name}.c")
for name in sorted(os.listdir(os.path.join(work, "deps/libuv/src/unix"))):
    if name.endswith(".h"):
        put(f"deps/libuv/src/unix/{name}")

# --- mbedTLS (crypto only)
put("deps/mbedtls/LICENSE")
put_tree("deps/mbedtls/include", headers)
for name in MBEDTLS_CRYPTO:
    put(f"deps/mbedtls/library/{name}.c")
for name in sorted(os.listdir(os.path.join(work, "deps/mbedtls/library"))):
    if name.endswith(".h"):
        put(f"deps/mbedtls/library/{name}")
for part in ("everest", "p256-m"):
    put_tree(f"deps/mbedtls/3rdparty/{part}", lambda n: n.endswith((".c", ".h")) or n.startswith("LICENSE"))

# --- ada, miniz
for name in ("ada.cpp", "ada.h", "ada_c.h"):
    put(f"deps/ada/{name}")
for name in ("miniz.c", "miniz.h"):
    put(f"deps/miniz/{name}")
for name in sorted(os.listdir(os.path.join(work, "deps/miniz"))):
    if name.upper().startswith("LICENSE"):
        put(f"deps/miniz/{name}")

# --- module maps. SwiftPM would otherwise build each public header directory as one clang module, and
# the vendored headers are not self-contained. The dependency modules are empty: their headers are
# included textually through the header search path. Only CTxiki exposes a header to Swift.
MODULE_MAPS = {
    "deps/quickjs": "CTxikiQuickJS",
    "deps/libuv/include": "CTxikiUV",
    "deps/mbedtls/include": "CTxikiMbedCrypto",
    "deps/ada": "CTxikiAda",
    "deps/miniz": "CTxikiMiniz",
}
for rel, name in MODULE_MAPS.items():
    path = os.path.join(out, rel, "module.modulemap")
    open(path, "w").write(f"module {name} {{\n    export *\n}}\n")
    copied.append(rel + "/module.modulemap")
path = os.path.join(out, "src/ito/include/module.modulemap")
open(path, "w").write('module CTxiki {\n    header "ito_js.h"\n    export *\n}\n')
copied.append("src/ito/include/module.modulemap")

# --- notices shipped with the app
parts = [
    ("txiki.js (MIT)", "LICENSE"),
    ("quickjs-ng (MIT)", "deps/quickjs/LICENSE"),
    ("libuv (MIT)", "deps/libuv/LICENSE"),
    ("libuv additional notices", "deps/libuv/LICENSE-extra"),
    ("Mbed TLS (Apache-2.0 OR GPL-2.0-or-later; used under Apache-2.0)", "deps/mbedtls/LICENSE"),
]
for name in ("LICENSE-MIT", "LICENSE-APACHE", "LICENSE"):
    path = os.path.join(work, "deps/ada", name)
    if os.path.exists(path):
        parts.append((f"ada URL parser ({name})", f"deps/ada/{name}"))
text = ["Third-party software in the JavaScript runtime (js_runtime_v1)\n"]
for title, rel in parts:
    path = os.path.join(work, rel)
    if os.path.exists(path):
        text.append("=" * 72 + f"\n{title}\n" + "=" * 72 + "\n" + open(path, encoding="utf-8", errors="replace").read().strip() + "\n")
text.append("miniz is in the public domain (MIT-style notice in its header). ada is MIT or Apache-2.0.\n")
os.makedirs(os.path.dirname(notices), exist_ok=True)
open(notices, "w", encoding="utf-8").write("\n".join(text))

# --- provenance
import hashlib
import subprocess

def git(*args):
    return subprocess.run(["git", "-C", work, *args], check=True, capture_output=True, text=True).stdout

patch_dir = os.path.join(os.path.dirname(os.path.abspath(__file__)), "patches")
lines = [
    "txiki.js runtime vendored for ito-runner (js_runtime_v1). Do not edit by hand: Scripts/update-txiki.sh",
    "reproduces this directory from upstream.",
    "",
    "upstream  https://github.com/saghul/txiki.js",
    "commit    " + git("rev-parse", "HEAD").strip(),
    "version   " + "26.11.0",
    "",
    "submodules used (path, commit):",
]
for line in git("submodule", "status").splitlines():
    sha, path = line.strip().lstrip("+-U").split()[:2]
    if path in ("deps/quickjs", "deps/libuv", "deps/mbedtls"):
        lines.append(f"  {path}  {sha}")
lines += ["", "patches applied on top of upstream (sha256), then the two JS bundles are regenerated:"]
for name in sorted(os.listdir(patch_dir)):
    if name.endswith(".patch"):
        lines.append("  " + hashlib.sha256(open(os.path.join(patch_dir, name), "rb").read()).hexdigest()[:16] + "  " + name)
lines += ["", "left out of the upstream tree: libwebsockets, wamr, sqlite3, mimalloc, tweetnacl, tests, docs, website, benchmarks,",
          "the CLI, the REPL, the worker bootstrap and every compiled-out module (process, ffi, http server, posix-socket,",
          "udp, dns, tls, signals, worker, wasm, sqlite, fswatch, websocket, native http client)."]
open(os.path.join(out, "UPSTREAM"), "w").write("\n".join(lines) + "\n")
copied.append("UPSTREAM")

print(f"copied {len(copied)} files")
