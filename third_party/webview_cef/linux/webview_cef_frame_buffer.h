#ifndef WEBVIEW_CEF_FRAME_BUFFER_H_
#define WEBVIEW_CEF_FRAME_BUFFER_H_

#include <cstddef>
#include <cstdint>
#include <mutex>
#include <utility>
#include <vector>

// Hands the page's frames from CEF's thread to Flutter's render thread.
//
// Flutter reads the pixels after the call that asked for them has returned, so
// the frame it was given must stay as it is until it asks again. There are
// therefore two frames: CEF writes the back one, Flutter reads the front one,
// and they change places when Flutter asks and there is something new. Both are
// used again for every frame, instead of a new allocation of several MB each.
class WebviewCefFrameBuffer
{
public:
  // CEF's thread: |write| fills the pixels of a new frame, width * height * 4
  // bytes.
  template <typename Writer>
  void Write(uint32_t width, uint32_t height, Writer write)
  {
    std::lock_guard<std::mutex> lock(mutex_);
    back_.pixels.resize(static_cast<size_t>(width) * height * 4);
    back_.width = width;
    back_.height = height;
    write(back_.pixels.data());
    fresh_ = true;
    empty_ = false;
  }

  // Flutter's render thread: the newest frame, or null when there is none. It
  // stays valid until the next call.
  const uint8_t *Read(uint32_t *width, uint32_t *height)
  {
    std::lock_guard<std::mutex> lock(mutex_);
    if (empty_)
    {
      front_ = Frame();
    }
    else if (fresh_)
    {
      std::swap(front_, back_);
      fresh_ = false;
    }
    *width = front_.width;
    *height = front_.height;
    return front_.pixels.empty() ? nullptr : front_.pixels.data();
  }

  // Any thread: forgets the page, so the next tab does not start with it. The
  // front frame may be being read right now; Read lets go of it.
  void Clear()
  {
    std::lock_guard<std::mutex> lock(mutex_);
    back_ = Frame();
    fresh_ = false;
    empty_ = true;
  }

private:
  struct Frame
  {
    std::vector<uint8_t> pixels;
    uint32_t width = 0;
    uint32_t height = 0;
  };

  std::mutex mutex_;
  Frame front_;
  Frame back_;
  // The back frame is newer than the front one.
  bool fresh_ = false;
  // No frame since the start or the last Clear.
  bool empty_ = true;
};

#endif // WEBVIEW_CEF_FRAME_BUFFER_H_
