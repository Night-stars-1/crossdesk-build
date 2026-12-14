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
# Both the regular job and the 1.7.10-5 test launcher put #uid at index 4.
first_install=true
retired=/Library/PrivilegedHelperTools/cn.crossdesk.loginwindow-launcher
previous_program=""
if [[ -e "$agent" || -L "$agent" ]]; then
    if [[ -L "$agent" || ! -f "$agent" ||
          "$(/usr/bin/stat -f '%u:%Lp' "$agent")" != 0:[0-7][0145][0145] ]]; then
        echo "Unsafe CrossDesk login window agent file." >&2
        exit 1
    fi
    binding="$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:4' "$agent")"
    [[ "$binding" =~ ^#[0-9]+$ ]] || exit 1
    previous_program="$(/usr/libexec/PlistBuddy -c 'Print :ProgramArguments:0' "$agent")"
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

# The login window launches agents as root. Drop privileges before executing
# any application code, and never copy remote access credentials into the plist.
temporary="$(/usr/bin/mktemp "$agent_dir/.cn.crossdesk.loginwindow.XXXXXX")"
trap '/bin/rm -f "$temporary"' EXIT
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
        <string>/usr/bin/sudo</string>
        <string>-n</string>
        <string>-H</string>
        <string>-u</string>
        <string>#$host_uid</string>
        <string>--</string>
        <string>$executable</string>
        <string>--macos-login-window</string>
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
/bin/mv -f "$temporary" "$agent"

# Retire only a known test build, and only after replacing its job. Leave
# unrelated files and other builds alone even if they share the same name.
if [[ "$previous_program" == "$retired" && -f "$retired" && ! -L "$retired" &&
      ! -L "${retired%/*}" &&
      "$(/usr/bin/stat -f '%u:%Lp' "${retired%/*}")" == 0:[0-7][0145][0145] &&
      "$(/usr/bin/stat -f '%u:%g:%Lp:%l' "$retired")" == 0:0:755:1 ]]; then
    case "$(/usr/bin/shasum -a 256 "$retired" | /usr/bin/awk '{print $1}')" in
        6c3959595cf258dea25ddc9f0c6b860836586bc5d64a9c510b2a4d9a36dd8767|\
        ccd9584324d1df9080980f9e04654ce8cd044b62ad9f1eb6c221c899a7096f3f)
            /bin/rm -f "$retired" || echo "Could not remove the unused test launcher." >&2
            ;;
    esac
fi
