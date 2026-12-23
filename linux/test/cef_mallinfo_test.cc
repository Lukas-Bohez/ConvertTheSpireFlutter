// With more than 2 GiB on the heap, the mallinfo() a library gets must not
// report a negative size (linux/runner/cef_mallinfo.cc, #69).

#include <dlfcn.h>
#include <malloc.h>

#include <cstdio>
#include <cstdlib>

int main() {
  // Not touched, so it takes address space but no memory.
  void* volatile block = malloc(2362232012u);
  if (block == nullptr) {
    fprintf(stderr, "no 2.2 GiB block to test with\n");
    return 1;
  }
  // Looked up the way libcef.so's call is.
  using MallInfo = struct mallinfo (*)();
  auto function = reinterpret_cast<MallInfo>(dlsym(RTLD_DEFAULT, "mallinfo"));
  if (function == nullptr) {
    fprintf(stderr, "no mallinfo\n");
    return 1;
  }
  const struct mallinfo info = function();
  printf("arena %d, hblkhd %d, uordblks %d\n", info.arena, info.hblkhd,
         info.uordblks);
  // What Chromium works out from them.
  const long long total = static_cast<long long>(info.arena) + info.hblkhd;
  const bool ok = info.arena >= 0 && info.hblkhd > 0 && info.uordblks >= 0 &&
                  total <= 2147483647LL;
  if (!ok) fprintf(stderr, "FAILED: the heap size overflowed\n");
  free(block);
  return ok ? 0 : 1;
}
