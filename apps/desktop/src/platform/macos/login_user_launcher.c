// A LoginWindow LaunchAgent initially runs as root. This one-shot executable
// links only libSystem. It relinquishes that identity before loading any app
// code. It is never setuid and accepts no executable path or remote commands.
#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <limits.h>
#include <pwd.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/stat.h>
#include <unistd.h>

static int login_window_active(void) {
  struct stat console;
  return stat("/dev/console", &console) == 0 && S_ISCHR(console.st_mode) &&
         console.st_uid == 0;
}

static int bind_account(const char *binding, struct passwd *account,
                        char *storage, size_t size) {
  if (binding[0] != '#' || !binding[1] ||
      strspn(binding + 1, "0123456789") != strlen(binding + 1)) return 0;
  errno = 0;
  const unsigned long number = strtoul(binding + 1, NULL, 10);
  if (errno || number < 500 || number > INT_MAX) return 0;
  const uid_t uid = (uid_t)number;
  struct passwd *result = NULL;
  if (getpwuid_r(uid, account, storage, size, &result) != 0 || !result ||
      account->pw_uid != uid || account->pw_gid == 0 ||
      !account->pw_dir || account->pw_dir[0] != '/' ||
      !account->pw_name || !*account->pw_name || account->pw_name[0] == '_' ||
      !strcasecmp(account->pw_name, "guest") ||
      !strcasecmp(account->pw_name, "nobody") ||
      !strcasecmp(account->pw_name, "root")) return 0;

  const gid_t gid = account->pw_gid;
  if (initgroups(account->pw_name, gid) != 0 || setgid(gid) != 0 ||
      setuid(uid) != 0) return 0;
  return getuid() == uid && geteuid() == uid && getgid() == gid &&
         getegid() == gid;
}

int main(int argc, char **argv) {
  const int check = argc == 3 && !strcmp(argv[1], "--check-user");
  if (!check && (argc != 5 || strcmp(argv[1], "--session") ||
                 strcmp(argv[2], "LoginWindow") || strcmp(argv[3], "--user")))
    return 1;
  if (getuid() != 0 || geteuid() != 0) return 1;
  if (!check && !login_window_active()) return 0;

  umask(0077);
  struct passwd user;
  char storage[16384];
  if (!bind_account(argv[argc - 1], &user, storage, sizeof(storage))) {
    fputs("CrossDesk: could not switch to the bound account\n", stderr);
    return 1;
  }
  if (check) {
    puts("CrossDesk: bound account verified without root privileges");
    return 0;
  }

  // A fixed target and a clean environment keep installation preferences,
  // paths, and inherited root descriptors out of the new process.
  static char app[] = "/Applications/CrossDesk.app/Contents/MacOS/CrossDesk";
  struct stat info;
  if (lstat(app, &info) != 0) return errno == ENOENT ? 0 : 1;
  if (!S_ISREG(info.st_mode) || (info.st_mode & (S_ISUID | S_ISGID))) return 1;
  char *home = NULL, *name = NULL, *login = NULL;
  if (asprintf(&home, "HOME=%s", user.pw_dir) < 0 ||
      asprintf(&name, "USER=%s", user.pw_name) < 0 ||
      asprintf(&login, "LOGNAME=%s", user.pw_name) < 0) return 1;
  char *args[] = {app, "--macos-login-window", NULL};
  char *env[] = {home, name, login, "PATH=/usr/bin:/bin:/usr/sbin:/sbin",
                 "CROSSDESK_LOGIN_LAUNCHER=bound-user", NULL};
  posix_spawnattr_t attr;
  if (posix_spawnattr_init(&attr) != 0 ||
      posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETEXEC |
                                     POSIX_SPAWN_CLOEXEC_DEFAULT) != 0) return 1;
  posix_spawn_file_actions_t actions;
  if (posix_spawn_file_actions_init(&actions) != 0) return 1;
  for (int fd = 0; fd <= 2; ++fd) {
    if (posix_spawn_file_actions_addopen(&actions, fd, "/dev/null",
                                         fd == 0 ? O_RDONLY : O_WRONLY, 0) != 0)
      return 1;
  }
  if (!login_window_active()) return 0;
  // SETEXEC replaces the launcher. Only errors return to this process.
  pid_t pid;
  const int error = posix_spawn(&pid, app, &actions, &attr, args, env);
  if (!error) return 0;
  fputs("CrossDesk: could not start the login host\n", stderr);
  return 1;
}
