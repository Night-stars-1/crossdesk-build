#include "mac_login_window_input.h"

#include <cmath>

#include "mac_injected_event.h"
#include "rd_log.h"

namespace crossdesk {
namespace {
using Clock = std::chrono::steady_clock;

const char* SessionFlag(CFDictionaryRef session, CFStringRef key) {
  const auto flag = session ? CFDictionaryGetValue(session, key) : nullptr;
  if (flag == kCFBooleanTrue) return "true";
  if (flag == kCFBooleanFalse) return "false";
  return "unknown";
}

bool CursorPosition(CGPoint& point) {
  const auto snapshot = CGEventCreate(nullptr);
  if (!snapshot) return false;
  point = CGEventGetLocation(snapshot);
  CFRelease(snapshot);
  return std::isfinite(point.x) && std::isfinite(point.y);
}

bool Near(CGPoint a, CGPoint b) {
  return std::abs(a.x - b.x) <= 2 && std::abs(a.y - b.y) <= 2;
}
}  // namespace

MacLoginWindowInput::MacLoginWindowInput(bool (*active)())
    : active_(active),
      source_(CGEventSourceCreate(kCGEventSourceStateCombinedSessionState)) {
  if (source_) CGEventSourceSetUserData(source_, kCrossDeskInjectedEvent);
}

MacLoginWindowInput::~MacLoginWindowInput() {
  if (source_) CFRelease(source_);
}

void MacLoginWindowInput::RefreshAccess(bool accessibility) {
  // Preflight only. Permission prompts belong to the signed-in desktop.
  const bool post = CGPreflightPostEventAccess();
  const bool allowed = accessibility && post;
  const bool previous = access_.exchange(allowed);
  if (!checked_ || previous != allowed) {
    LOG_INFO("LoginWindow: input access accessibility={} post_events={} target=session",
             accessibility, post);
    const auto session = CGSessionCopyCurrentDictionary();
    LOG_INFO("LoginWindow: Quartz session available={} on_console={} login_done={}",
             session != nullptr, SessionFlag(session, kCGSessionOnConsoleKey),
             SessionFlag(session, kCGSessionLoginDoneKey));
    if (session) CFRelease(session);
    checked_ = true;
  }
}

bool MacLoginWindowInput::CanPost() const {
  return source_ && access_.load() && Active();
}

// Record each stage once per host, without input contents, coordinates,
// counts, controller identifiers or a per-keystroke timing trace.
bool MacLoginWindowInput::First(Stage stage) {
  return !(stages_.fetch_or(stage, std::memory_order_relaxed) & stage);
}

void MacLoginWindowInput::Filtered(bool keyboard) {
  if (First(keyboard ? kKeyboardFiltered : kPointerFiltered))
    LOG_WARN("LoginWindow: unsupported packet on {} input stream",
             keyboard ? "keyboard" : "pointer");
}

void MacLoginWindowInput::Received(bool keyboard, bool queued) {
  const auto stage = queued ? (keyboard ? kKeyboardReceived : kPointerReceived)
                            : (keyboard ? kKeyboardRejected : kPointerRejected);
  if (First(stage))
    LOG_INFO("LoginWindow: {} input received, queued={}",
             keyboard ? "keyboard" : "pointer", queued);
}

void MacLoginWindowInput::TrackPointerTarget(CGPoint target) {
  std::lock_guard lock(pointer_mutex_);
  if (checked_pointer_) return;
  if (check_after_ == Clock::time_point{} && !CursorPosition(initial_)) {
    checked_pointer_ = true;
    LOG_INFO("LoginWindow: pointer feedback unavailable");
    return;
  }
  target_ = target;
  check_after_ = Clock::now() + std::chrono::milliseconds(120);
}

void MacLoginWindowInput::CheckPointerPosition() {
  std::lock_guard lock(pointer_mutex_);
  if (check_after_ == Clock::time_point{} || Clock::now() < check_after_) return;
  check_after_ = {};
  // A click at the existing cursor position cannot demonstrate movement.
  if (!CanPost() || Near(initial_, target_)) return;
  checked_pointer_ = true;
  CGPoint current{};
  if (!CursorPosition(current)) {
    LOG_INFO("LoginWindow: pointer feedback unavailable");
    return;
  }
  LOG_INFO("LoginWindow: pointer feedback moved={} at_target={}",
           !Near(initial_, current), Near(target_, current));
}

bool MacLoginWindowInput::Post(CGEventRef event) {
  const auto type = CGEventGetType(event);
  const bool keyboard = type == kCGEventKeyDown || type == kCGEventKeyUp ||
                        type == kCGEventFlagsChanged;
  if (!keyboard && type != kCGEventScrollWheel && CanPost())
    TrackPointerTarget(CGEventGetLocation(event));
  // Check the console again here, including deferred releases on disconnect.
  if (!CanPost()) return false;
  CGEventPost(kCGSessionEventTap, event);
  // CGEventPost is void. Submission is not confirmation from the target UI.
  if (First(keyboard ? kKeyboardPosted : kPointerPosted))
    LOG_INFO("LoginWindow: {} event submitted to Quartz session",
             keyboard ? "keyboard" : "pointer");
  if ((type == kCGEventLeftMouseDown || type == kCGEventRightMouseDown ||
       type == kCGEventOtherMouseDown) && First(kButtonDownPosted))
    LOG_INFO("LoginWindow: mouse button down submitted to Quartz session");
  return true;
}

}  // namespace crossdesk
