// A mallinfo() that cannot report a negative heap size.
//
// glibc's mallinfo() counts in 32-bit ints, which turn negative once the heap
// is larger than 2 GiB. Chromium (libcef.so, the in-app browser) calls it for
// its memory reports, which it makes by itself from time to time, and stops
// the process on a negative number. On Linux CEF runs inside the app's own
// process, so that closed the whole app: playback, downloads and all (#69).
//
// The program is searched for a function before the libraries are, so with
// this one exported (see CMakeLists.txt) libcef.so calls it instead of
// glibc's. The numbers come from mallinfo2(), which counts in size_t, and stop
// at a value that is still valid when Chromium adds two of them up.
//
// scripts/test_linux_native.sh tests this, scripts/package_linux.sh checks that
// the built program exports it.

#include <dlfcn.h>
#include <malloc.h>

#include <climits>
#include <cstddef>

namespace {

// glibc's struct mallinfo2, spelled out so this also builds against a glibc
// without it (older than 2.33).
struct HeapInfo {
  size_t arena;
  size_t ordblks;
  size_t smblks;
  size_t hblks;
  size_t hblkhd;
  size_t usmblks;
  size_t fsmblks;
  size_t uordblks;
  size_t fordblks;
  size_t keepcost;
};

int Capped(size_t value) {
  constexpr size_t kMax = INT_MAX / 2;
  return static_cast<int>(value > kMax ? kMax : value);
}

}  // namespace

extern "C" __attribute__((visibility("default"))) struct mallinfo
mallinfo() noexcept {
  using MallInfo2 = HeapInfo (*)();
  static const MallInfo2 mallinfo2_function =
      reinterpret_cast<MallInfo2>(dlsym(RTLD_DEFAULT, "mallinfo2"));

  struct mallinfo result = {};
  // Without mallinfo2 there is no number to trust: report an empty heap.
  if (mallinfo2_function == nullptr) {
    return result;
  }
  const HeapInfo info = mallinfo2_function();
  result.arena = Capped(info.arena);
  result.ordblks = Capped(info.ordblks);
  result.smblks = Capped(info.smblks);
  result.hblks = Capped(info.hblks);
  result.hblkhd = Capped(info.hblkhd);
  result.usmblks = Capped(info.usmblks);
  result.fsmblks = Capped(info.fsmblks);
  result.uordblks = Capped(info.uordblks);
  result.fordblks = Capped(info.fordblks);
  result.keepcost = Capped(info.keepcost);
  return result;
}
