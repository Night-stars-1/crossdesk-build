#include "mac_login_window_input.h"

#include "mac_injected_event.h"
#include "rd_log.h"

namespace crossdesk {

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

bool MacLoginWindowInput::Post(CGEventRef event) {
  // Check the console again here, including deferred releases on disconnect.
  if (!CanPost()) return false;
  CGEventPost(kCGSessionEventTap, event);
  const auto type = CGEventGetType(event);
  const bool keyboard = type == kCGEventKeyDown || type == kCGEventKeyUp ||
                        type == kCGEventFlagsChanged;
  // CGEventPost is void. Submission is not confirmation from the target UI.
  if (First(keyboard ? kKeyboardPosted : kPointerPosted))
    LOG_INFO("LoginWindow: {} event submitted to Quartz session",
             keyboard ? "keyboard" : "pointer");
  return true;
}

}  // namespace crossdesk
