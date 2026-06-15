# Provider manifest gap (surfaced by the scala-cli cross-compile POC)

## What broke

Cross-compiling `test-project-native` (sttp + static curl) to `linux-aarch64`
in a hermetic toolchain (zig, no system dev packages) fails to link with a
cascade of undefined symbols:

- OpenSSL — `X509_STORE_free`, `SSL_*`, `UI_*`
- zstd — `ZSTD_*`
- libidn2 — `idn2_to_ascii_8z`, `idn2_*`
- libunistring (a libidn2 dep) — `uc_*`, `u8_to_u32`, `uninorm_nfc`, `u32_normalize`

## Root cause

`sn-provider-curl/src/main/resources/sn-provider.json` describes the
`linux-aarch64` curl entry as:

```json
"linux-aarch64": {
  "binary": "libcurl.a",
  "flags-groups": [["-lpthread"], ["-ldl"], ["-lz"]]
}
```

But the bundled `libcurl.a` was built with OpenSSL (TLS), zstd, and a real
libidn2 (which itself needs libunistring) compiled in. A fully static link
therefore needs `-lssl -lcrypto -lzstd -lidn2 -lunistring` **and the `.a` files
behind them** — none of which the manifest declares. The shipped `libidn2.a`
is only a *stub* (`"stub": true`, `flags-groups: []`).

This isn't scala-cli-specific. The sbt path has the same gap; it's just
*masked* on a native Linux host where `libssl.so`, `libz.so`, etc. are already
on the linker's search path. A hermetic / cross build makes it explicit because
nothing is implicitly findable.

## How the manifest is consumed (constraints)

From `core/.../NativeExtract.scala` (`mergeFlags`):

- `binary` → the named `.a` is extracted to `libDir` and added to the link by
  **absolute path**. Self-contained.
- `flags-groups` → emitted as **raw linker flags**, deduped by group. `-lssl`
  only resolves if a `libssl.{a,so}` is already findable on the search path.
- Emission order: `-L<libDir>` ++ `binary` args (in config-declaration order)
  ++ deduped flag groups. So **config order in the JSON is load-bearing** for
  static link order.

## Options

### A — Make the provider self-contained (recommended)

Ship the dependency archives in the provider JAR and reference each via
`binary` (so they're linked by path, not by search-path lookup). The schema
already allows many configs:

```json
{ "config-name": "curl",
  "linux-aarch64": { "binary": "libcurl.a",     "flags-groups": [["-lpthread"], ["-ldl"]] } },
{ "config-name": "curl-deps-ssl",
  "linux-aarch64": { "binary": "libssl.a",       "flags-groups": [] } },
{ "config-name": "curl-deps-crypto",
  "linux-aarch64": { "binary": "libcrypto.a",    "flags-groups": [] } },
{ "config-name": "curl-deps-z",
  "linux-aarch64": { "binary": "libz.a",         "flags-groups": [] } },
{ "config-name": "curl-deps-zstd",
  "linux-aarch64": { "binary": "libzstd.a",      "flags-groups": [] } },
{ "config-name": "curl-deps-idn2",
  "linux-aarch64": { "binary": "libidn2.a",      "flags-groups": [] } },
{ "config-name": "curl-deps-unistring",
  "linux-aarch64": { "binary": "libunistring.a", "flags-groups": [] } }
```

- Makes the manifest truthful and the link hermetic on every host.
- Requires `download-curl.sh` (or the upstream `kubuszok/curl-natives` build)
  to also vendor these `.a`s per platform.
- Caveat: relies on config-declaration order for static link order
  (curl -> ssl/idn2 -> crypto -> unistring/z/zstd). See option C.
- Cost: larger provider JAR (OpenSSL etc. x 6 platforms).

### B — Build curl with fewer dependencies

Rebuild `libcurl.a` against a minimal feature set (no IDN, no zstd, and a
smaller/absent TLS backend) so its transitive closure matches what
`flags-groups` already lists. Smallest JAR, simplest manifest — but loses curl
features, and it's a change to the curl build (`download-curl.sh` / upstream),
not the manifest.

### C — Order-independent linking (orthogonal, do alongside A)

In `NativeExtract.mergeFlags`, wrap the linked archives in
`-Wl,--start-group ... -Wl,--end-group` (GNU ld / lld) so static link order
stops mattering. Removes the implicit "JSON config order matters" footgun that
option A introduces. (No-op for the MSVC linker on Windows, which already does
multi-pass archive resolution — gate it to non-Windows.)

## What NOT to do

Append `["-lssl"], ["-lcrypto"], ["-lidn2"], ["-lzstd"], ["-lunistring"]` to
`flags-groups`. It papers over the gap on dev machines while still breaking
hermetic and cross builds — the worst failure mode, because it's invisible until
someone cross-compiles. The flags-groups mechanism assumes the lib is already
findable; these deps are not.

## Recommendation

**A + C**: vendor the dependency archives as `binary` configs (truthful,
hermetic) and add `--start-group` wrapping in core (kills the ordering
fragility). Keeps the manifest the single source of truth and makes
cross-compilation behave identically everywhere.
