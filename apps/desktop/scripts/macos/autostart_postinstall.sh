#!/bin/bash
set -eu

# Only run the installed binary on the live system volume. Use each user's
# identity to read their settings and update their own LaunchAgent.
[[ "${3:-}" == / && "${2%/}" == /Applications && "$EUID" == 0 ]] || exit 0
executable=/Applications/CrossDesk.app/Contents/MacOS/CrossDesk
[[ -x "$executable" ]] || exit 0

agent_dir=/Library/LaunchAgents
agent="$agent_dir/cn.crossdesk.loginwindow.plist"
if [[ ! -e "$agent_dir" && ! -L "$agent_dir" ]]; then
    /usr/bin/install -d -o root -g wheel -m 0755 "$agent_dir"
fi
if [[ -L "$agent_dir" || ! -d "$agent_dir" ||
      "$(/usr/bin/stat -f '%u:%Lp' "$agent_dir")" != 0:[0-7][0145][0145] ]]; then
    echo "Cannot safely install the CrossDesk login window agent." >&2
    exit 1
fi

# An update may run while a different account is on the console. Retain
# the previous binding and respect the original user's autostart preference.
first_install=true
if [[ -e "$agent" || -L "$agent" ]]; then
    if [[ -L "$agent" || ! -f "$agent" ||
          "$(/usr/bin/stat -f '%u:%Lp' "$agent")" != 0:[0-7][0145][0145] ]]; then
        echo "Unsafe CrossDesk login window agent file." >&2
        exit 1
    fi
    binding="$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:4' "$agent")"
    [[ "$binding" =~ ^#[0-9]+$ ]] || exit 1
    host_uid="${binding#\#}"
    first_install=false
else
    host_uid="$(/usr/bin/stat -f '%u' /dev/console)"
fi

local_host=false
while read -r account uid; do
    [[ "$uid" =~ ^[0-9]+$ && "$uid" -ge 500 && "$account" != nobody ]] || continue
    if [[ "$uid" == "$host_uid" && "$account" != _* &&
          "$account" != Guest && "$account" != guest && "$account" != root ]]; then
        local_host=true
    fi
    /usr/bin/sudo -n -H -u "#$uid" -- /bin/sh -c '
        if [ -f "$HOME/.cache/CrossDesk/config.ini" ] ||
           [ -f "$HOME/Library/LaunchAgents/CrossDesk.plist" ]; then
            exec "$1" --autostart-migrate
        fi' sh "$executable" ||
        echo "CrossDesk will retry startup migration on the next launch for $account." >&2
done < <(/usr/bin/dscl . -list /Users UniqueID)

if [[ "$local_host" != true ]]; then
    echo "No eligible local CrossDesk account. Run the installer from a local desktop session to set up login window access." >&2
    exit 0
fi

# Install the signed, one-shot account switcher from the installer itself.
# The launchd entry must never run code from the replaceable .app as root.
helper_dir=/Library/PrivilegedHelperTools
helper_name=cn.crossdesk.loginwindow-launcher
helper="$helper_dir/$helper_name"
source_helper="$(/usr/bin/dirname "$0")/$helper_name"
if [[ ! -e "$helper_dir" && ! -L "$helper_dir" ]]; then
    /usr/bin/install -d -o root -g wheel -m 0755 "$helper_dir"
fi
if [[ -L "$helper_dir" || ! -d "$helper_dir" ||
      "$(/usr/bin/stat -f '%u:%Lp' "$helper_dir")" != 0:[0-7][0145][0145] ||
      -L "$helper" || ( -e "$helper" && ! -f "$helper" ) ||
      ! -f "$source_helper" || -L "$source_helper" ]]; then
    echo "Cannot safely install the CrossDesk login user launcher." >&2
    exit 1
fi

temporary="$(/usr/bin/mktemp "$agent_dir/.cn.crossdesk.loginwindow.XXXXXX")"
helper_tmp=""
trap '/bin/rm -f "$temporary"; if [[ -n "$helper_tmp" ]]; then /bin/rm -f "$helper_tmp"; fi' EXIT
helper_tmp="$(/usr/bin/mktemp "$helper_dir/.cn.crossdesk.loginwindow-launcher.XXXXXX")"
/usr/bin/install -o root -g wheel -m 0755 "$source_helper" "$helper_tmp"
if [[ "$(/usr/bin/shasum -a 256 "$helper_tmp" | /usr/bin/awk '{print $1}')" != '@CROSSDESK_LAUNCHER_SHA256@' ]]; then
    echo "The CrossDesk login user launcher does not match this installer." >&2
    exit 1
fi
/usr/bin/codesign --verify --strict -R="identifier \"$helper_name\"" "$helper_tmp"
# Exercise the actual account change before replacing a working job. This
# option exits before loading the app or opening its profile.
"$helper_tmp" --check-user "#$host_uid"

# Keep the binding at ProgramArguments[4] so earlier installers also retain
# the same user when rolling back. No command or path is supplied by the app.
/bin/cat > "$temporary" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>Label</key><string>cn.crossdesk.loginwindow</string>
    <key>AssociatedBundleIdentifiers</key><string>cn.crossdesk.app</string>
    <key>LimitLoadToSessionType</key><string>LoginWindow</string>
    <key>ProgramArguments</key>
    <array>
        <string>$helper</string>
        <string>--session</string>
        <string>LoginWindow</string>
        <string>--user</string>
        <string>#$host_uid</string>
    </array>
    <key>RunAtLoad</key><true/>
    <key>KeepAlive</key>
    <dict><key>SuccessfulExit</key><false/></dict>
    <key>ThrottleInterval</key><integer>30</integer>
    <key>ExitTimeOut</key><integer>5</integer>
</dict>
</plist>
EOF
/usr/bin/plutil -lint "$temporary"
/usr/sbin/chown root:wheel "$temporary"
/bin/chmod 0644 "$temporary"
if [[ "$first_install" == true ]]; then
    /usr/bin/sudo -n -H -u "#$host_uid" -- "$executable" --macos-prepare-login-host
fi
/bin/mv -f "$helper_tmp" "$helper"
/bin/mv -f "$temporary" "$agent"
