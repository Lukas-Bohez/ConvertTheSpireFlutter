#!/usr/bin/env bash
# Tests the C++ the Linux app adds around the browser (CEF), without Flutter
# or CEF, so it takes seconds:
#
#   scripts/test_linux_native.sh
#
# scripts/package_linux.sh checks that the built program exports its mallinfo().
set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
CXX="${CXX:-c++}"
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT

echo "== mallinfo with a heap of more than 2 GiB"
"$CXX" -std=c++14 -Wall -Werror -O2 -Wl,--export-dynamic-symbol=mallinfo \
  "$ROOT/linux/test/cef_mallinfo_test.cc" "$ROOT/linux/runner/cef_mallinfo.cc" \
  -ldl -o "$OUT/mallinfo"
"$OUT/mallinfo"

for sanitizer in thread address,undefined; do
  echo "== Browser frames between threads ($sanitizer)"
  "$CXX" -std=c++17 -Wall -Werror -g -O1 "-fsanitize=$sanitizer" -pthread \
    "$ROOT/linux/test/frame_buffer_test.cc" -o "$OUT/frames"
  # ThreadSanitizer cannot place its memory with the most address
  # randomisation newer kernels use.
  setarch "$(uname -m)" -R "$OUT/frames"
done

echo "OK"
