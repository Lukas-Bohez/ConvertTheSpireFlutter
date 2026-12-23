// The page's frames go from CEF's thread to Flutter's without being freed or
// changed while Flutter reads them (webview_cef_frame_buffer.h). Built with
// ThreadSanitizer and AddressSanitizer by scripts/test_linux_native.sh.

#include "../../third_party/webview_cef/linux/webview_cef_frame_buffer.h"

#include <cstdio>
#include <cstring>
#include <thread>

#define CHECK(condition)                                              \
  do {                                                                \
    if (!(condition)) {                                               \
      fprintf(stderr, "FAILED line %d: %s\n", __LINE__, #condition);  \
      return 1;                                                       \
    }                                                                 \
  } while (0)

static void Fill(WebviewCefFrameBuffer& frames, uint32_t width,
                 uint32_t height, uint8_t value) {
  frames.Write(width, height, [&](uint8_t* pixels) {
    memset(pixels, value, static_cast<size_t>(width) * height * 4);
  });
}

int main() {
  uint32_t width = 9, height = 9;
  {
    WebviewCefFrameBuffer frames;
    CHECK(frames.Read(&width, &height) == nullptr);
    CHECK(width == 0 && height == 0);

    Fill(frames, 4, 2, 7);
    const uint8_t* first = frames.Read(&width, &height);
    CHECK(first != nullptr && width == 4 && height == 2 && first[31] == 7);
    // A new frame of another size leaves the one being read alone.
    Fill(frames, 64, 64, 8);
    CHECK(first[0] == 7 && first[31] == 7);
    CHECK(frames.Read(&width, &height)[64 * 64 * 4 - 1] == 8);
    CHECK(width == 64 && height == 64);
    // Nothing new: the same frame again.
    CHECK(frames.Read(&width, &height)[0] == 8);

    // A closed tab's page does not show in the next one.
    const uint8_t* open = frames.Read(&width, &height);
    frames.Clear();
    CHECK(open[0] == 8);
    CHECK(frames.Read(&width, &height) == nullptr && width == 0);
    Fill(frames, 1, 1, 9);
    CHECK(frames.Read(&width, &height)[3] == 9);
  }

  // Both threads at once, with frames of changing size, and tabs that close.
  WebviewCefFrameBuffer frames;
  std::thread cef([&] {
    for (int i = 0; i < 4000; i++) {
      const uint32_t side = 16 + i % 48;
      Fill(frames, side, side, static_cast<uint8_t>(i));
      if (i % 97 == 0) frames.Clear();
    }
  });
  bool torn = false;
  for (int i = 0; i < 4000; i++) {
    const uint8_t* pixels = frames.Read(&width, &height);
    if (pixels == nullptr) continue;
    const size_t size = static_cast<size_t>(width) * height * 4;
    for (size_t j = 1; j < size; j++) torn |= pixels[j] != pixels[0];
  }
  cef.join();
  CHECK(!torn);
  printf("frames OK\n");
  return 0;
}
