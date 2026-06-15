# POC: cross-compiling Scala Native to linux-aarch64 with scala-cli + zig

This is a proof-of-concept that reproduces the core idea of `multiarch-scala`'s
Scala Native cross-compilation flow — **but driven by [scala-cli] instead of
sbt**. It cross-compiles a Scala Native app that uses a statically-linked native
`curl` (via sttp) to `linux-aarch64`, from a macOS arm64 host.

It is the scala-cli equivalent of:

- `ZigCross.crossSettings(Platform.LinuxAarch64)` — using `zig cc`/`zig c++` as a
  cross-compiling clang, and
- the `sn-provider-curl` provider — linking the platform's static `libcurl.a`
  with the `linux-aarch64` linker flags from `sn-provider.json`.

## Result

```
$ ./build.sh
...
Wrote .../app-linux-aarch64, run it with ...

$ file app-linux-aarch64
app-linux-aarch64: ELF 64-bit LSB executable, ARM aarch64, ... for GNU/Linux

$ docker run --rm --platform linux/arm64 \
    -v "$PWD/app-linux-aarch64:/app:ro" arm64v8/ubuntu:24.04 /app
multiarch-scala native test application (scala-cli POC)
Platform: Linux / aarch64
HTTP status: 200
HTTP client test: OK
Done.
```

The binary makes a real HTTP request through the statically-linked curl — the
same check `test-project-native` runs under sbt.

## How it maps to the sbt plugin

| sbt plugin                                   | here                                              |
|----------------------------------------------|---------------------------------------------------|
| `ZigCross.clangWrapper` / `clangPPWrapper`   | `zig-cc-linux-aarch64` / `zig-cxx-linux-aarch64`  |
| `nativeConfig.withClang(...).withClangPP(...)` | `--native-clang` / `--native-clangpp`           |
| `Platform.LinuxAarch64.zigTarget`            | `-target aarch64-linux-gnu.2.42` in the wrappers  |
| sn-provider `libcurl.a` (linux-aarch64)      | `native/libcurl.a`                                |
| sn-provider flags-groups + extracted `.a`s   | the `--native-linking` flags in `build.sh`        |

## Files

- `main.scala` — the app + `//> using` directives (platform, scala version,
  Scala Native version, sttp dep). The cross-compile/link wiring lives in
  `build.sh` because scala-cli directives take literal strings and can't
  interpolate absolute paths or nix store locations.
- `zig-cc-linux-aarch64`, `zig-cxx-linux-aarch64` — drop-in clang/clang++
  wrappers that prepend `-target aarch64-linux-gnu.2.42`.
- `native/libcurl.a` — the prebuilt static curl for linux-aarch64, copied
  verbatim from `sn-provider-curl/natives/linux-aarch64/`.
- `build.sh` — resolves the toolchain + dependency libs via nix and invokes
  `scala-cli --power package ... --native`.

## Requirements

- `scala-cli`
- `nix` (used to provide `zig` and the static aarch64-linux dependency libraries)
- `docker` (only to *run* the resulting Linux binary on a non-Linux host)

## Running

```sh
./build.sh                      # produces ./app-linux-aarch64
./build.sh /tmp/myapp           # custom output path
```

## What was harder than the sbt path, and why

The point of the POC — *scala-cli + zig cross-compiles Scala Native and links the
provider's static curl* — works cleanly. The extra effort was all in **static
linking of curl's transitive C dependencies**, which is orthogonal to scala-cli:

1. **curl headers at compile time.** sttp's bundled `scala-native/ffi.c` does
   `#include <curl/curl.h>`. The provider ships only the `.a` (link-time), so the
   arch-independent curl headers must be on the C include path
   (`--native-compile -I<curl>/include`).

2. **curl's transitive deps.** This `libcurl.a` was built against OpenSSL, zlib,
   zstd, and a real libidn2 (which itself needs libunistring). Static linking
   requires every one of those as an aarch64-linux `.a`. The `sn-provider-curl`
   manifest's `linux-aarch64` flags-groups only list `-lpthread -ldl -lz` and ship
   a *stub* libidn2 — so a from-scratch static link needs more than the provider
   currently carries. `build.sh` cross-builds the missing `.a`s via nix. This gap
   is identical whether you drive the link from sbt or scala-cli.

3. **glibc version skew.** The nixpkgs static libs reference glibc 2.38+ symbols
   (e.g. `__isoc23_strtol`). zig's bundled glibc stubs must be at least that new,
   so the wrappers pin `-target aarch64-linux-gnu.2.42` to match nixpkgs' glibc.

[scala-cli]: https://scala-cli.virtuslab.org
