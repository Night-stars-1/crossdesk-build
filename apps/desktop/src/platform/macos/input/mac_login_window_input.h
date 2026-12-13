#pragma once

#include <CoreGraphics/CoreGraphics.h>

#include <atomic>

namespace crossdesk {

// The LoginWindow host has its own Quartz session. Keep its event source
// alive until both controllers and the serial input worker have stopped.
class MacLoginWindowInput final {
 public:
  explicit MacLoginWindowInput(bool (*active)());
  ~MacLoginWindowInput();
  MacLoginWindowInput(const MacLoginWindowInput&) = delete;
  MacLoginWindowInput& operator=(const MacLoginWindowInput&) = delete;

  CGEventSourceRef source() const { return source_; }
  void RefreshAccess(bool accessibility);
  bool Active() const { return active_(); }
  bool CanPost() const;
  void Filtered(bool keyboard);
  void Received(bool keyboard, bool queued);
  bool Post(CGEventRef event);

 private:
  enum Stage : unsigned {
    kPointerReceived = 1, kKeyboardReceived = 2,
    kPointerRejected = 4, kKeyboardRejected = 8,
    kPointerPosted = 16, kKeyboardPosted = 32,
    kPointerFiltered = 64, kKeyboardFiltered = 128,
  };
  bool First(Stage stage);

  bool (*const active_)();
  const CGEventSourceRef source_;
  std::atomic<bool> access_{false};
  std::atomic<unsigned> stages_{0};
  bool checked_ = false;
};

// Ordinary desktop sessions retain their existing HID event path.
inline bool PostMacInput(CGEventRef event, MacLoginWindowInput* login) {
  if (login) return login->Post(event);
  CGEventPost(kCGHIDEventTap, event);
  return true;
}

}  // namespace crossdesk
