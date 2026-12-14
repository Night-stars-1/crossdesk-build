#!/bin/bash
# On-demand, read-only. Never print raw OS messages, account names, IDs,
# addresses, configuration contents or input data.
set -u
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C
if [[ "$(uname -s)" != Darwin || "$EUID" == 0 ]]; then
    echo '请在已登录的 Mac 上以普通用户运行。' >&2
    exit 1
fi
app="${1:-/Applications/CrossDesk.app}"
job=/Library/LaunchAgents/cn.crossdesk.loginwindow.plist
file="$HOME/Library/Logs/CrossDesk/loginwindow/crossdesk.log"
value() { plutil -extract "$2" raw -o - "$1" 2>/dev/null; }
version="$(value "$app/Contents/Info.plist" CFBundleShortVersionString)"
[[ "$version" =~ ^v?[0-9][0-9.-]*$ ]] || version=unknown
signature=unverified
if codesign --verify --deep --strict "$app" >/dev/null 2>&1; then signature=valid; fi
printf 'macOS=%s CrossDesk=%s signature=%s\n' "$(sw_vers -productVersion)" "$version" "$signature"

agent=missing
binding=unknown
if [[ -f "$job" ]]; then
    agent=unexpected
    case "$(value "$job" ProgramArguments.0)" in
        /usr/bin/sudo)
            if [[ "$(value "$job" ProgramArguments.1)" == -n &&
                  "$(value "$job" ProgramArguments.2)" == -H &&
                  "$(value "$job" ProgramArguments.3)" == -u &&
                  "$(value "$job" ProgramArguments.5)" == -- &&
                  "$(value "$job" ProgramArguments.6)" == /Applications/CrossDesk.app/Contents/MacOS/CrossDesk &&
                  "$(value "$job" ProgramArguments.7)" == --macos-login-window &&
                  "$(value "$job" LimitLoadToSessionType)" == LoginWindow ]]; then
                agent=standard
            fi ;;
        /Library/PrivilegedHelperTools/cn.crossdesk.loginwindow-launcher) agent=old-launcher ;;
    esac
    account="$(value "$job" ProgramArguments.4)"
    if [[ "$account" =~ ^#[0-9]+$ ]]; then
        if [[ "$account" == "#$(id -u)" ]]; then binding=current; else binding=other; fi
    fi
fi
autostart=missing
if [[ -f "$HOME/Library/LaunchAgents/CrossDesk.plist" ]]; then autostart=present; fi
boot="$(sysctl -n kern.boottime | awk -F'[=,]' 'NR==1 {printf "%.0f\n",$2+0}')"
if [[ ! "$boot" =~ ^[0-9]{9,}$ ]]; then
    echo 'boot=unknown'
    exit 1
fi
since="$(date -r "$boot" '+%Y-%m-%d %H:%M:%S')" || exit 1
updated=unknown
modified="$(stat -f %m "$job" 2>/dev/null)"
if [[ "$modified" =~ ^[0-9]+$ ]]; then
    if (( modified > boot )); then updated=after-boot; else updated=before-boot; fi
fi
printf 'agent=%s binding=%s autostart=%s job_written=%s\n' "$agent" "$binding" "$autostart" "$updated"

# System logging starts in main, before the app can open a user-owned file.
# A restricted or unavailable log is different from no matching events.
early="$(/usr/bin/log show --last boot --style compact --predicate 'process == "CrossDesk" AND eventMessage BEGINSWITH "CrossDesk LoginWindow:"' 2>/dev/null)"
if [[ $? != 0 ]]; then
    echo 'system_log=unavailable'
else
    printf '%s\n' "$early" | awk '
        /CrossDesk LoginWindow: entered main build=/ {step="entered-main"; count++}
        /CrossDesk LoginWindow: invalid account/ {step="account"}
        /CrossDesk LoginWindow: console unavailable/ {step="console-unavailable"}
        /CrossDesk LoginWindow: console already in use/ {step="console-in-use"}
        /CrossDesk LoginWindow: account lookup failed/ {step="account-lookup"}
        /CrossDesk LoginWindow: account home mismatch/ {step="home-mismatch"}
        /CrossDesk LoginWindow: client lock failed/ {step="client-lock"}
        END {printf "main_starts=%d last_early_event=%s\n",count,step ? step : "not-recorded"}'
fi
if [[ ! -r "$file" ]]; then echo 'app_log=unavailable'; exit 0; fi

# Use only this boot and fixed labels, including when the same binary has
# started repeatedly. An older build must never look like current evidence.
awk -v since="$since" '
    substr($0,1,1)!="[" || substr($0,2,19)<since {next}
    /Build identity: CrossDesk=/ {
        revision="unknown"
        if (match($0,/CrossDesk=[0-9a-f]+/) && RLENGTH>=18) revision=substr($0,RSTART+10,8)
        stage="started"
        starts++
    }
    /LoginWindow: bound account ready/ {stage="profile"}
    /LoginWindow: existing owner profile unavailable/ {stage="profile-unavailable"}
    /LoginWindow: autostart or ID access disabled/ {stage="configuration"}
    /LoginWindow: autostart disabled/ {stage="autostart-disabled"}
    /LoginWindow: ID access disabled/ {stage="id-disabled"}
    /LoginWindow: host settings incomplete/ {stage="settings-incomplete"}
    /LoginWindow: saved host not available/ {stage="host-unavailable"}
    /LoginWindow: trusted devices unavailable/ {stage="trust-unavailable"}
    /LoginWindow: SDL event initialization failed|LoginWindow: Quartz session event source unavailable/ {stage="initialization"}
    /LoginWindow: starting ID host/ {stage="starting"}
    /LoginWindow: macOS permissions unavailable/ {stage="permissions"}
    /LoginWindow: input devices unavailable/ {stage="devices-unavailable"}
    /LoginWindow: keyboard and pointer ready/ {stage="devices-ready"}
    /LoginWindow: peer setup failed|Create peer instance failed/ {stage="peer-failed"}
    /Peer initialization finished/ {stage="peer-ready"}
    /Signaling still offline/ {stage="timeout"; retries++}
    /LoginWindow: signaling failed/ {stage="signal-failed"}
    /LoginWindow: signaling closed/ {stage="signal-closed"}
    /LoginWindow: signaling reconnecting/ {stage="reconnecting"}
    /LoginWindow: signaling server restarting/ {stage="server-restarting"}
    /LoginWindow: signaling TLS certificate rejected/ {stage="certificate-rejected"}
    /Connected to signal server/ {stage="connected"; online=1}
    /LoginWindow: authorized controller connected/ {stage="controller"; controller=1}
    /LoginWindow: pointer feedback moved=true/ {moved="yes"}
    /LoginWindow: pointer feedback moved=false/ && !moved {moved="no"}
    /LoginWindow: keyboard input received, queued=true/ {keyboard=1}
    /LoginWindow: pointer input received, queued=true/ {pointer=1}
    /LoginWindow: stopped, releasing device identity/ {stopped=1}
    END {
        if (!starts) {print "app_log=no-build-this-boot"; exit}
        printf "app_starts=%d last_build=%s last_stage=%s retries=%d\n",starts,revision,stage?stage:"unknown",retries
        printf "observed_this_boot online=%d controller=%d pointer=%d keyboard=%d moved=%s stopped=%d\n",online,controller,pointer,keyboard,moved?moved:"unknown",stopped
    }' "$file"
