#!/usr/bin/env bash
# Shared by the app, virtual microphone and both installer architectures.
# Only Developer ID builds have an Apple team, runtime timestamp and installer
# identity. A self-signed app uses the same certificate across rebuilds.

SIGN_IDENTITY="${CROSSDESK_MACOS_SIGN_IDENTITY:--}"
SELF_SIGNED_SHA1="${CROSSDESK_MACOS_SELF_SIGNED_SHA1:-}"
if [[ -n "$SELF_SIGNED_SHA1" ]]; then
    if [[ ! "$SELF_SIGNED_SHA1" =~ ^[0-9a-fA-F]{40}$ ]]; then
        echo "CROSSDESK_MACOS_SELF_SIGNED_SHA1 must be a 40-digit certificate fingerprint." >&2
        exit 1
    fi
    if [[ "$SIGN_IDENTITY" != "-" || -n "${CROSSDESK_MACOS_INSTALLER_IDENTITY:-}" ||
          -n "${CROSSDESK_MACOS_NOTARY_PROFILE:-}" ]]; then
        echo "Do not mix self-signing with Developer ID signing or notarization." >&2
        exit 1
    fi
    SIGNING_MODE=self-signed
    SIGN_IDENTITY="$SELF_SIGNED_SHA1"
    # Apple's requirement language identifies a certificate by its SHA-1
    # fingerprint. Pin the leaf, never just the app ID or a certificate name.
    CERT_REQUIREMENT="certificate leaf = H\"$SELF_SIGNED_SHA1\""
    APP_REQUIREMENT="identifier \"cn.crossdesk.app\" and $CERT_REQUIREMENT"
elif [[ "$SIGN_IDENTITY" == "Developer ID Application: "* ]]; then
    SIGNING_MODE=developer-id
elif [[ "$SIGN_IDENTITY" == "-" ]]; then
    SIGNING_MODE=ad-hoc
else
    echo "Use a Developer ID Application name, '-' or CROSSDESK_MACOS_SELF_SIGNED_SHA1." >&2
    exit 1
fi

SIGN_ARGS=(--force --sign "$SIGN_IDENTITY")
if [[ "$SIGNING_MODE" == developer-id ]]; then
    SIGN_ARGS+=(--options runtime --timestamp)
elif [[ "$SIGNING_MODE" == self-signed ]]; then
    SIGN_ARGS+=(--timestamp=none)
fi
if [[ -n "${CROSSDESK_MACOS_KEYCHAIN:-}" ]]; then
    SIGN_ARGS+=(--keychain "$CROSSDESK_MACOS_KEYCHAIN")
fi

PRODUCT_SIGN_ARGS=()
if [[ -n "${CROSSDESK_MACOS_INSTALLER_IDENTITY:-}" ]]; then
    if [[ "$SIGNING_MODE" != developer-id ||
          "$CROSSDESK_MACOS_INSTALLER_IDENTITY" != "Developer ID Installer: "* ||
          "${SIGN_IDENTITY##* (}" != "${CROSSDESK_MACOS_INSTALLER_IDENTITY##* (}" ]]; then
        echo "The Developer ID Application and Installer identities must belong to the same team." >&2
        exit 1
    fi
    PRODUCT_SIGN_ARGS+=(--sign "$CROSSDESK_MACOS_INSTALLER_IDENTITY" --timestamp)
    if [[ -n "${CROSSDESK_MACOS_KEYCHAIN:-}" ]]; then
        PRODUCT_SIGN_ARGS+=(--keychain "$CROSSDESK_MACOS_KEYCHAIN")
    fi
fi

LOGIN_LAUNCHER_ID=cn.crossdesk.loginwindow-launcher

verify_login_launcher() {
    local file="$1" arch="$2" requirement="identifier \"$LOGIN_LAUNCHER_ID\""
    if [[ ! -f "$file" || ! -x "$file" || -L "$file" || -u "$file" || -g "$file" ]]; then
        echo "Invalid login user launcher: $file" >&2
        return 1
    fi
    lipo "$file" -verify_arch "$arch"
    if [[ "$SIGNING_MODE" == self-signed ]]; then
        requirement+=" and $CERT_REQUIREMENT"
    elif [[ "$SIGNING_MODE" == developer-id ]]; then
        local team="${SIGN_IDENTITY##* (}"
        requirement+=" and anchor apple generic and certificate leaf[subject.OU] = \"${team%)}\""
    fi
    codesign --verify --strict --all-architectures -R="$requirement" "$file"
    if ! otool -L "$file" | awk '
        NR > 1 && $1 != "/usr/lib/libSystem.B.dylib" { unexpected = 1 }
        END { exit(NR == 2 && !unexpected ? 0 : 1) }'; then
        echo "Login user launcher must link only libSystem." >&2
        return 1
    fi
    echo "Verified signed login user launcher ($arch, libSystem only)"
}

verify_packaged_login_launcher() {
    local file="$1" arch="$2" digest
    verify_login_launcher "$file" "$arch"
    digest="$(/usr/bin/shasum -a 256 "$file" | /usr/bin/awk '{print $1}')"
    [[ "$digest" =~ ^[0-9a-f]{64}$ ]]
    /bin/bash -n "${file%/*}/postinstall"
    /usr/bin/grep -Fq "'$digest'" "${file%/*}/postinstall"
}

configure_installer_signing() {
    if [[ ( "$SIGNING_MODE" == developer-id || -n "${CROSSDESK_MACOS_NOTARY_PROFILE:-}" ) &&
          -z "${CROSSDESK_MACOS_INSTALLER_IDENTITY:-}" ]]; then
        echo "Developer ID packaging requires CROSSDESK_MACOS_INSTALLER_IDENTITY." >&2
        exit 1
    fi
    case "$SIGNING_MODE" in
        developer-id)
            PERMISSION_NOTICE="使用同一团队的 Developer ID 升级时，通常可以沿用已有权限。从未签名或临时签名版升级时，请退出旧版并启动新版，按提示重新授权。"
            ;;
        self-signed)
            PERMISSION_NOTICE="此应用使用自签名证书，安装包未经 Apple 公证。首次切换签名时，请退出旧版，在系统设置中为新版重新授权。以后使用同一证书升级时通常可以沿用权限。"
            ;;
        ad-hoc)
            PERMISSION_NOTICE="此应用使用临时签名。更新后可能需要在系统设置中移除旧的 CrossDesk 条目，再为新版授权。"
            ;;
    esac
}
