#include "application/gui_application.h"

#include "platform/single_instance.h"
#include "rd_log.h"

#include <SDL3/SDL.h>
#import <Foundation/Foundation.h>
#include <os/log.h>
#include <pwd.h>
#include <signal.h>
#include <sys/stat.h>
#include <unistd.h>

#include <atomic>
#include <chrono>
#include <cstdio>
#include <cstdlib>
#include <filesystem>
#include <thread>

namespace crossdesk {
namespace {
std::atomic<bool> terminating{false};
static_assert(std::atomic<bool>::is_always_lock_free);

void EndLoginSession(int) { terminating.store(true, std::memory_order_relaxed); }

enum class ConsoleState { kUnavailable, kLoginWindow, kSignedIn };

ConsoleState ReadConsoleState() {
  struct stat console {};
  if (stat("/dev/console", &console) != 0 || !S_ISCHR(console.st_mode))
    return ConsoleState::kUnavailable;
  return console.st_uid == 0 ? ConsoleState::kLoginWindow : ConsoleState::kSignedIn;
}

bool AtLoginWindow() {
  if (terminating.load(std::memory_order_relaxed)) return false;
  if (ReadConsoleState() == ConsoleState::kLoginWindow) return true;
  // Never resume a connection from the previous login session.
  terminating.store(true, std::memory_order_relaxed);
  return false;
}

// WindowServer or a transport callback can block the main thread during
// sign-in. The read-only host must still let go of its socket and client
// lease before the Aqua agent stops waiting. Never signal another process.
class LoginWindowHandoff {
 public:
  LoginWindowHandoff() : worker_([this] {
    using namespace std::chrono_literals;
    while (!finished_ && AtLoginWindow()) std::this_thread::sleep_for(100ms);
    const auto deadline = std::chrono::steady_clock::now() + 3s;
    while (!finished_) {
      if (std::chrono::steady_clock::now() >= deadline) _exit(EXIT_SUCCESS);
      std::this_thread::sleep_for(50ms);
    }
  }) {}

  ~LoginWindowHandoff() {
    finished_ = true;
    worker_.join();
  }

 private:
  std::atomic<bool> finished_{false};
  std::thread worker_;
};

bool OwnedPath(const std::filesystem::path& path, bool directory = false) {
  struct stat info {};
  if (lstat(path.c_str(), &info) != 0 || info.st_uid != getuid() ||
      (info.st_mode & (S_IWGRP | S_IWOTH))) return false;
  return directory ? S_ISDIR(info.st_mode)
                   : S_ISREG(info.st_mode) && info.st_nlink == 1;
}
}  // namespace

// launchd starts this job only in LoginWindow. The installer arranges the
// switch to the console owner's uid before launching any CrossDesk code.
// Exit successfully on disabled/incomplete setups so launchd doesn't retry.
int GuiApplication::RunMacLoginWindow() {
  using namespace std::chrono_literals;
  using Clock = std::chrono::steady_clock;
  signal(SIGTERM, EndLoginSession);
  signal(SIGINT, EndLoginSession);
  // A failed lookup during boot must not look like a successful sign-in
  // to launchd. Only the startup path requests a throttled retry.
  if (terminating.load(std::memory_order_relaxed)) return 0;
  const auto console = ReadConsoleState();
  if (console == ConsoleState::kUnavailable) {
    os_log_error(OS_LOG_DEFAULT, "CrossDesk LoginWindow: console unavailable, retrying");
    return 1;
  }
  if (console == ConsoleState::kSignedIn) {
    os_log(OS_LOG_DEFAULT, "CrossDesk LoginWindow: console already in use");
    std::fputs("CrossDesk LoginWindow: console already in use\n", stderr);
    return 0;
  }
  const auto* user = getpwuid(getuid());
  if (!user || !user->pw_dir) {
    os_log_error(OS_LOG_DEFAULT, "CrossDesk LoginWindow: account lookup failed, retrying");
    return 1;
  }
  const char* home = std::getenv("HOME");
  if (!home || *home != '/' || std::filesystem::path(home) != user->pw_dir) {
    os_log_error(OS_LOG_DEFAULT, "CrossDesk LoginWindow: account home mismatch");
    return 0;
  }
  umask(0077);
  unsetenv("XDG_CACHE_HOME");
  unsetenv("XDG_CONFIG_HOME");

  platform::SingleInstanceGuard client;
  std::string error;
  const auto result = client.TryAcquire(platform::InstanceRole::kClient, error);
  if (result != platform::InstanceResult::kAcquired) {
    os_log_error(OS_LOG_DEFAULT, "CrossDesk LoginWindow: client lock failed, busy=%d",
                 result == platform::InstanceResult::kAlreadyRunning);
    return 1;
  }
  if (!AtLoginWindow()) return 0;
  LoginWindowHandoff handoff;

  unattended_host_ = true;
  path_manager_ = std::make_unique<PathManager>("CrossDesk");
  const auto cache = path_manager_->GetCachePath();
  const auto config = path_manager_->GetConfigPath();
  const auto trusted = config / "trusted-devices";
  cache_path_ = cache.string();
  exec_log_path_ = path_manager_->GetLogPath() / "loginwindow";
  dll_log_path_ = exec_log_path_.string();
  InitializeLogger();
  LOG_INFO("LoginWindow: bound account ready, client lock acquired");
  if (!OwnedPath(cache, true) || !OwnedPath(cache / "config.ini") ||
      !OwnedPath(cache / "secure_cache_v3.enc") || !OwnedPath(config, true) ||
      !OwnedPath(trusted, true) || !OwnedPath(trusted / "identity.json") ||
      !OwnedPath(trusted / "devices.json")) {
    LOG_WARN("LoginWindow: existing owner profile unavailable; open CrossDesk after login");
    return 0;
  }
  config_center_ = std::make_unique<ConfigCenter>(
      (cache / "config.ini").string(), ConfigCenter::LoadMode::ReadOnly);
  if (!config_center_->IsEnableAutostart()) {
    LOG_INFO("LoginWindow: autostart disabled");
    return 0;
  }
  if (!IdConnectionsAllowed()) {
    LOG_INFO("LoginWindow: ID access disabled");
    return 0;
  }
  if (!config_center_->HasLoginHostSettings()) {
    LOG_WARN("LoginWindow: host settings incomplete");
    return 0;
  }
  if (!settings_.LoadExistingHost()) {
    LOG_WARN("LoginWindow: saved host not available");
    return 0;
  }
  InitializeTrustedDevices(trusted);
  if (!trusted_devices_) {
    LOG_WARN("LoginWindow: trusted devices unavailable");
    return 0;
  }
  if (!SDL_Init(SDL_INIT_EVENTS)) {
    LOG_ERROR("LoginWindow: SDL event initialization failed: {}", SDL_GetError());
    return 1;
  }
  mac_login_input_ = std::make_unique<MacLoginWindowInput>(AtLoginWindow);
  if (!mac_login_input_->source()) {
    LOG_WARN("LoginWindow: Quartz session event source unavailable");
    SDL_Quit();
    return AtLoginWindow() ? 1 : 0;
  }
  devices_.Initialize();
  Clock::time_point next_attempt{}, next_check{};
  bool retry_permissions = false;
  bool setup_failed = false;
  LOG_INFO("LoginWindow: starting ID host with existing device identity and key events");
  while (AtLoginWindow()) {
    @autoreleasepool {
      const auto now = Clock::now();
      if (now >= next_check) {
        next_check = now + 3s;
        if (!config_center_->IsEnableAutostart()) {
          LOG_INFO("LoginWindow: autostart disabled");
          break;
        }
        const bool screen = CheckScreenRecordingPermission();
        const bool input = CheckAccessibilityPermission();
        mac_login_input_->RefreshAccess(input);
        if (!screen || !input) {
          LOG_WARN("LoginWindow: macOS permissions unavailable (screen={}, input={})",
                   screen, input);
          retry_permissions = true;
          break;
        }
      }
      HandleSessionCleanup();
      if (!peer_ && now >= next_attempt && IdConnectionsAllowed() &&
          !connection_peer_cleanup_.valid()) {
        next_attempt = now + 3s;
        if (CreateConnectionPeer() != 0) {
          if (!setup_failed) LOG_WARN("LoginWindow: peer setup failed, retrying");
          setup_failed = true;
          CloseConnectionPeer();
        } else if (peer_) {
          setup_failed = false;
        }
      }
      // An initialized peer can stall before the transport schedules a retry.
      // Share the desktop's timeout and its TLS, rejection and backoff guards.
      if (!AtLoginWindow()) break;
      TickSignalReconnect();
      TickControllerTrust();
      devices_.UpdateInteractions();
      mac_login_input_->CheckPointerPosition();
      ShareLocalCursorState();
      // Service native screen/input callbacks without creating a GUI window.
      CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.016, false);
      std::this_thread::sleep_until(now + 16ms);
    }
  }
  LOG_INFO("LoginWindow: closing host");
  stopping_ = true;
  // Stop accepting callbacks and frames before waiting for the input worker.
  CloseAllRemoteSessions();
  remote_input_.Stop();
  // Continue servicing native callbacks while MiniRTC leaves the session.
  while (connection_peer_cleanup_.valid() &&
         connection_peer_cleanup_.wait_for(10ms) != std::future_status::ready) {
    @autoreleasepool {
      CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.016, false);
    }
  }
  WaitForSessionCleanup();
  keyboard_.ReleaseAllRemotePressedKeys("login_window_exit");
  devices_.DestroyDevices();
  devices_.DestroyFactories();
  privacy_.Shutdown();
  SDL_Quit();
  LOG_INFO("LoginWindow: stopped, releasing device identity");
  // TCC may not be ready at boot. Use launchd's throttled retry only while
  // this is still the login session, with no running transport in between.
  return retry_permissions && AtLoginWindow() ? 1 : 0;
}
}  // namespace crossdesk
