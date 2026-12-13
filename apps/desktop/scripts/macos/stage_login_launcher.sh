#!/usr/bin/env bash
set -euo pipefail

scripts="$(cd "$(dirname "$0")" && pwd)"
source "$scripts/signing.sh"
arch="${1:?Expected target architecture}"
destination="${2:?Expected installer scripts directory}"
launcher="$destination/$LOGIN_LAUNCHER_ID"

# Stage this with the installer scripts, never from an installed, potentially
# user-replaced .app. The login host itself stays inside the application.
xcrun --sdk macosx clang -std=gnu11 -Os -Wall -Wextra -Werror \
    -arch "$arch" -mmacosx-version-min=14.0 \
    "$scripts/../../src/platform/macos/login_user_launcher.c" -o "$launcher"
args=("${SIGN_ARGS[@]}" --identifier "$LOGIN_LAUNCHER_ID")
if [[ "$SIGNING_MODE" != developer-id ]]; then
    args+=(--options runtime)
fi
if [[ "$SIGNING_MODE" == self-signed ]]; then
    args+=(--requirements "=designated => identifier \"$LOGIN_LAUNCHER_ID\" and $CERT_REQUIREMENT")
fi
codesign "${args[@]}" "$launcher"
verify_login_launcher "$launcher" "$arch"

# Bind the installer script to the exact signed bytes for this architecture.
digest="$(/usr/bin/shasum -a 256 "$launcher" | /usr/bin/awk '{print $1}')"
[[ "$digest" =~ ^[0-9a-f]{64}$ ]]
/usr/bin/sed "s/@CROSSDESK_LAUNCHER_SHA256@/$digest/" \
    "$scripts/autostart_postinstall.sh" > "$destination/postinstall"
chmod 0755 "$destination/postinstall"
