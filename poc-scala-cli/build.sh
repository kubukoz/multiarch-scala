#!/usr/bin/env bash
# Cross-compile this Scala Native app to linux-aarch64 from any host, using
# scala-cli + zig. This is the scala-cli equivalent of the sbt plugin's
# `MultiArchNativeReleasePlugin` / `ZigCross` flow.
#
# Requirements on PATH: scala-cli, nix (used here to provide zig, curl headers,
# and the static aarch64-linux dependency libs curl was built against).
set -euo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="${1:-$HERE/app-linux-aarch64}"

# curl's public headers are architecture-independent declarations; sttp's
# bundled ffi.c does `#include <curl/curl.h>`, so they must be on the C include
# path at compile time (the static .a only matters at link time).
CURL_INC="$(nix build nixpkgs#curl.dev --no-link --print-out-paths)/include"
echo "curl headers: $CURL_INC"

# The provider's libcurl.a was built against OpenSSL (TLS), libidn2 (IDN), and
# zlib. The sn-provider ships only libcurl.a + a *stub* libidn2.a, so the real
# transitive deps must come from somewhere. We cross-build them as static
# aarch64-linux-gnu archives via nix. (In the sbt flow these would be baked into
# the provider JAR or the manifest's flags-groups.)
ZLIB_LIB="$(nix build 'nixpkgs#pkgsCross.aarch64-multiplatform.zlib.static' \
  --no-link --print-out-paths)/lib"
OSSL_LIB="$(nix build --impure --expr \
  'let p = (builtins.getFlake "nixpkgs").legacyPackages.aarch64-darwin.pkgsCross.aarch64-multiplatform; in (p.openssl.override { static = true; }).out' \
  --no-link --print-out-paths)/lib"
IDN2_LIB="$(nix build --impure --expr \
  'let p = (builtins.getFlake "nixpkgs").legacyPackages.aarch64-darwin.pkgsCross.aarch64-multiplatform; in (p.libidn2.overrideAttrs (o: { dontDisableStatic = true; configureFlags = (o.configureFlags or []) ++ [ "--enable-static" "--enable-shared" ]; })).out' \
  --no-link --print-out-paths)/lib"
ZSTD_LIB="$(nix build --impure --expr \
  'let p = (builtins.getFlake "nixpkgs").legacyPackages.aarch64-darwin.pkgsCross.aarch64-multiplatform; in (p.zstd.override { static = true; }).out' \
  --no-link --print-out-paths)/lib"
# libidn2 depends on libunistring for Unicode normalization.
UNISTR_LIB="$(nix build --impure --expr \
  'let p = (builtins.getFlake "nixpkgs").legacyPackages.aarch64-darwin.pkgsCross.aarch64-multiplatform; in (p.libunistring.overrideAttrs (o: { dontDisableStatic = true; configureFlags = (o.configureFlags or []) ++ [ "--enable-static" ]; })).out' \
  --no-link --print-out-paths)/lib"
echo "aarch64 zlib:    $ZLIB_LIB"
echo "aarch64 openssl: $OSSL_LIB"
echo "aarch64 libidn2: $IDN2_LIB"
echo "aarch64 zstd:    $ZSTD_LIB"

# Scala Native emits `-lcurl` and `-lidn2` from the @link annotations in sttp's
# NIR, so it resolves those two BY NAME from the -L search paths. We stage a lib
# dir whose libcurl.a is the provider's archive and whose libidn2.a is the real
# (non-stub) cross-built one, then expose every dep dir via -L.
STAGE="$HERE/.lib-aarch64-linux"
rm -rf "$STAGE"; mkdir -p "$STAGE"
ln -sf "$HERE/native/libcurl.a" "$STAGE/libcurl.a"
ln -sf "$IDN2_LIB/libidn2.a"     "$STAGE/libidn2.a"

# Run inside a nix shell so the zig wrapper scripts find `zig` on PATH.
exec nix shell nixpkgs#zig --command \
  scala-cli --power package "$HERE/main.scala" -o "$OUT" -f --native \
    --native-clang    "$HERE/zig-cc-linux-aarch64" \
    --native-clangpp  "$HERE/zig-cxx-linux-aarch64" \
    --native-compile  "-I$CURL_INC" \
    --native-linking  "-L$STAGE" \
    --native-linking  "-L$OSSL_LIB" \
    --native-linking  "-L$ZLIB_LIB" \
    --native-linking  "-L$ZSTD_LIB" \
    --native-linking  "-L$UNISTR_LIB" \
    --native-linking  "-lssl" \
    --native-linking  "-lcrypto" \
    --native-linking  "-lz" \
    --native-linking  "-lzstd" \
    --native-linking  "-lunistring" \
    --native-linking  "-lpthread" \
    --native-linking  "-ldl"
