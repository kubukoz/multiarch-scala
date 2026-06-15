//> using platform scala-native
//> using scala 3.8.3
//> using nativeVersion 0.5.10
//> using dep com.softwaremill.sttp.client4::core::4.0.19

// ── Cross-compilation to linux-aarch64 via zig ──────────────────────────
// The clang/clang++ replacements (zig wrapper scripts embedding
// `-target aarch64-linux-gnu`) and the curl static-lib link flags are NOT set
// here as directives, because scala-cli directives take literal strings and
// cannot resolve absolute paths or store locations. build.sh injects them on
// the command line instead:
//   --native-clang <abs>/zig-cc-linux-aarch64
//   --native-clang-pp <abs>/zig-cxx-linux-aarch64
//   --native-linking -L<abs>/native
//   --native-linking <abs>/native/libcurl.a --native-linking <abs>/native/libidn2.a
//   --native-linking -lpthread --native-linking -ldl --native-linking -lz
//   --native-compile -I<curl-headers>/include
// This mirrors ZigCross.crossSettings(Platform.LinuxAarch64) + the curl
// sn-provider.json manifest (linux-aarch64 flags-groups: -lpthread, -ldl, -lz).
// See build.sh.

package testapp

import sttp.client4.quick.*

object Main {
  def main(args: Array[String]): Unit = {
    println("multiarch-scala native test application (scala-cli POC)")
    println(s"Platform: ${System.getProperty("os.name", "native")} / ${System.getProperty("os.arch", "unknown")}")

    // Make a real HTTP request to verify the curl native library was linked.
    // HTTP (not HTTPS) since the static curl build may lack a TLS backend.
    val response = quickRequest.get(uri"http://httpbin.org/get").send()

    println(s"HTTP status: ${response.code}")
    if (response.code.isSuccess) println("HTTP client test: OK")
    else { println("HTTP client test: FAILED"); sys.exit(1) }
    println("Done.")
  }
}
