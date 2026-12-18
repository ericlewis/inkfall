# LLDB public headers

Inkfall imports LLDB's public C++ API through [Swift C++ interop](https://www.swift.org/documentation/cxx-interop/).
Xcode 27.3 includes the framework binary but omits the public SB headers.
This directory contains the unmodified header dependencies of
[`Sources/InkfallCaptureLLDB/LLDB.h`](../../Sources/InkfallCaptureLLDB/LLDB.h) from
[swiftlang/llvm-project at swift-6.4.4-RELEASE](https://github.com/swiftlang/llvm-project/tree/b665d3e35c3c225c729256d26f44c187d9681a70/lldb/include/lldb).
Their blob IDs were checked against that revision. See [LICENSE.TXT](LICENSE.TXT)
for the LLVM license and exceptions.

These headers are build inputs only. The capture helper links against
LLDB.framework from [Command Line Tools or Xcode](../../docs/capture.md#developer-tools).
The same headers passed fixture checks with Command Line Tools 27.2 and
Xcode 27.3. A new toolchain may require an updated
header set. To refresh, check out the corresponding llvm-project revision,
use `xcrun clang++ -std=c++20 -I /path/to/lldb/include -x c++ -MM Sources/InkfallCaptureLLDB/LLDB.h`
to list the dependencies, and preserve their paths under `include/`. Check the
license and run both debugger fixtures before relying on a new pairing.
