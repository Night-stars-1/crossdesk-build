#pragma once

#include <CoreGraphics/CoreGraphics.h>

#include <atomic>
#include <chrono>
#include <mutex>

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
  void CheckPointerPosition();

 private:
  enum Stage : unsigned {
    kPointerReceived = 1, kKeyboardReceived = 2,
    kPointerRejected = 4, kKeyboardRejected = 8,
    kPointerPosted = 16, kKeyboardPosted = 32,
    kPointerFiltered = 64, kKeyboardFiltered = 128,
    kButtonDownPosted = 256,
  };
  bool First(Stage stage);
  void TrackPointerTarget(CGPoint target);

  bool (*const active_)();
  const CGEventSourceRef source_;
  std::atomic<bool> access_{false};
  std::atomic<unsigned> stages_{0};
  bool checked_ = false;

  // Coalesce one burst of authorized pointer input on the worker. Read the
  // cursor back on the host loop, without blocking input or logging positions.
  std::mutex pointer_mutex_;
  std::chrono::steady_clock::time_point check_after_{};
  CGPoint initial_{}, target_{};
  bool checked_pointer_ = false;
};

// Ordinary desktop sessions retain their existing HID event path.
inline bool PostMacInput(CGEventRef event, MacLoginWindowInput* login) {
  if (login) return login->Post(event);
  CGEventPost(kCGHIDEventTap, event);
  return true;
}

}  // namespace crossdesk
