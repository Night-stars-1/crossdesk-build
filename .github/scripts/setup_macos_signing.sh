#!/usr/bin/env bash
set -euo pipefail
# Never echo commands containing imported certificate or notarization secrets.
set +x

if [[ "${GITHUB_ACTIONS:-}" != "true" ]]; then
    echo "This script prepares an isolated GitHub Actions signing keychain." >&2
    exit 1
fi
: "${RUNNER_TEMP:?RUNNER_TEMP is required}"
: "${GITHUB_ENV:?GITHUB_ENV is required}"
: "${GITHUB_OUTPUT:?GITHUB_OUTPUT is required}"

SIGNING_DIR="$RUNNER_TEMP/crossdesk-macos-signing"
KEYCHAIN_PATH="$SIGNING_DIR/signing.keychain-db"
APP_P12="$SIGNING_DIR/application.p12"
INSTALLER_P12="$SIGNING_DIR/installer.p12"
TRUSTED_CERT="$SIGNING_DIR/self-signed.cer"
NOTARY_PROFILE="crossdesk-notary"

remove_signing_credentials() {
    local status=0
    # Some macOS releases wait for a GUI authorization dialog even under
    # sudo -n. Bound the security process itself, including when run as root.
    local -a bounded=(/usr/bin/perl -e 'alarm 20; exec @ARGV or die $!' /usr/bin/security)
    if [[ -f "$KEYCHAIN_PATH" ]]; then
        echo "Removing temporary signing keychain."
        "${bounded[@]}" delete-keychain "$KEYCHAIN_PATH" || status=1
    fi
    rm -f "$APP_P12" "$INSTALLER_P12" "$KEYCHAIN_PATH"
    if [[ -f "$TRUSTED_CERT" ]]; then
        echo "Removing temporary code signing trust."
        if ! sudo -n "${bounded[@]}" remove-trusted-cert -d "$TRUSTED_CERT"; then
            # Replace trustRoot with the default policy if removal needs a
            # GUI. No keychain is opened or populated by this operation.
            echo "::warning::Restoring default code signing trust for the build certificate."
            sudo -n "${bounded[@]}" add-trusted-cert -d -r unspecified -p codeSign "$TRUSTED_CERT" || status=1
        fi
    fi
    rm -rf "${SIGNING_DIR:?}"
    return "$status"
}

if [[ "${1:-}" == cleanup ]]; then
    remove_signing_credentials
    exit 0
fi

required=(MACOS_APP_CERTIFICATE_P12_BASE64 MACOS_P12_PASSWORD)
case "${MACOS_SIGNING_MODE:-}" in
    developer-id)
        required+=(MACOS_INSTALLER_CERTIFICATE_P12_BASE64 APPLE_ID APPLE_APP_SPECIFIC_PASSWORD APPLE_TEAM_ID)
        if [[ ! "${APPLE_TEAM_ID:-}" =~ ^[A-Z0-9]{10}$ ]]; then
            echo "APPLE_TEAM_ID must contain 10 uppercase letters or digits." >&2
            exit 1
        fi
        ;;
    self-signed)
        if [[ "${SIGNING_RUNNER:-}" != github-hosted ||
              ! "${MACOS_SELF_SIGNED_SHA1:-}" =~ ^[0-9a-fA-F]{40}$ ]]; then
            echo "Self-signing requires a GitHub-hosted runner and MACOS_SELF_SIGNED_SHA1." >&2
            exit 1
        fi
        ;;
    *) echo "Unexpected signing mode." >&2; exit 1 ;;
esac
for secret_name in "${required[@]}"; do
    if [[ -z "${!secret_name:-}" ]]; then
        echo "Missing required Actions secret: $secret_name" >&2
        exit 1
    fi
done

# Refuse to overwrite anything left by an unrelated task. Each hosted matrix
# runner has its own RUNNER_TEMP, and the workflow also cleans up with always().
umask 077
mkdir "$SIGNING_DIR"
cleanup_setup() {
    local status=$?
    rm -f "$APP_P12" "$INSTALLER_P12"
    if [[ "$status" -ne 0 ]]; then
        remove_signing_credentials || true
    fi
    exit "$status"
}
trap cleanup_setup EXIT

printf '%s' "$MACOS_APP_CERTIFICATE_P12_BASE64" | base64 --decode > "$APP_P12"
KEYCHAIN_PASSWORD="$(openssl rand -hex 32)"
security create-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN_PATH"
security set-keychain-settings -lut 21600 "$KEYCHAIN_PATH"
security unlock-keychain -p "$KEYCHAIN_PASSWORD" "$KEYCHAIN_PATH"

# codesign requires the identity's keychain on the user's search list even
# when --keychain is supplied. Preserve the runner's existing keychains so
# certificate-chain lookup continues to work. Deleting our temporary keychain
# during cleanup also removes its entry from the search list.
EXISTING_KEYCHAINS="$(security list-keychains -d user)"
KEYCHAIN_SEARCH_LIST=()
while IFS= read -r existing_keychain; do
    [[ -n "$existing_keychain" && "$existing_keychain" != "$KEYCHAIN_PATH" ]] || continue
    KEYCHAIN_SEARCH_LIST+=("$existing_keychain")
done <<< "$(printf '%s\n' "$EXISTING_KEYCHAINS" | sed -E 's/^[[:space:]]*"(.*)"[[:space:]]*$/\1/')"
security list-keychains -d user -s "$KEYCHAIN_PATH" \
    ${KEYCHAIN_SEARCH_LIST[@]+"${KEYCHAIN_SEARCH_LIST[@]}"}

security import "$APP_P12" -P "$MACOS_P12_PASSWORD" \
    -t cert -f pkcs12 -k "$KEYCHAIN_PATH" -T /usr/bin/codesign
if [[ "$MACOS_SIGNING_MODE" == developer-id ]]; then
    printf '%s' "$MACOS_INSTALLER_CERTIFICATE_P12_BASE64" | base64 --decode > "$INSTALLER_P12"
    security import "$INSTALLER_P12" -P "$MACOS_P12_PASSWORD" \
        -t cert -f pkcs12 -k "$KEYCHAIN_PATH" \
        -T /usr/bin/pkgbuild -T /usr/bin/productbuild -T /usr/bin/productsign
fi
# Allow the signing tools to use only this job's imported keys without a GUI
# password prompt. The user's login keychain and its access controls are untouched.
security set-key-partition-list -S apple-tool:,apple:,codesign: -s \
    -k "$KEYCHAIN_PASSWORD" "$KEYCHAIN_PATH" >/dev/null

if [[ "$MACOS_SIGNING_MODE" == self-signed ]]; then
    # Verify the single public certificate against the repository pin before
    # granting temporary code-signing trust on this disposable runner.
    cert_pem="$SIGNING_DIR/application.pem"
    security find-certificate -a -p "$KEYCHAIN_PATH" > "$cert_pem"
    if [[ "$(grep -c '^-----BEGIN CERTIFICATE-----' "$cert_pem")" != 1 ]]; then
        echo "Expected a single self-signed code signing certificate in the P12." >&2
        exit 1
    fi
    openssl verify -check_ss_sig -CAfile "$cert_pem" "$cert_pem"
    openssl x509 -in "$cert_pem" -outform der -out "$SIGNING_DIR/application.cer"
    fingerprint="$(shasum -a 1 "$SIGNING_DIR/application.cer" | awk '{print toupper($1)}')"
    if [[ "$fingerprint" != "$(tr 'a-f' 'A-F' <<< "$MACOS_SELF_SIGNED_SHA1")" ]]; then
        echo "The imported certificate does not match MACOS_SELF_SIGNED_SHA1." >&2
        exit 1
    fi
    mv "$SIGNING_DIR/application.cer" "$TRUSTED_CERT"
    # The identity already lives in the job's private keychain. Only set
    # the policy here, without opening that keychain as another user.
    sudo -n /usr/bin/security add-trusted-cert -d -r trustRoot -p codeSign "$TRUSTED_CERT"
    if ! security find-identity -v -p codesigning "$KEYCHAIN_PATH" |
         awk -v pin="$fingerprint" '$2 == pin { found++ } END { exit(found != 1) }'; then
        echo "Expected a valid self-signed code signing identity with its private key." >&2
        exit 1
    fi
    {
        printf 'CROSSDESK_MACOS_KEYCHAIN=%s\n' "$KEYCHAIN_PATH"
        printf 'CROSSDESK_MACOS_SELF_SIGNED_SHA1=%s\n' "$fingerprint"
    } >> "$GITHUB_ENV"
    echo "Prepared self-signed app identity $fingerprint."
    exit 0
fi

find_identity() {
    local policy="$1"
    local prefix="$2"
    security find-identity -v -p "$policy" "$KEYCHAIN_PATH" | \
        awk -F '"' -v prefix="$prefix" -v suffix=" ($APPLE_TEAM_ID)" '
            index($2, prefix) == 1 &&
            substr($2, length($2) - length(suffix) + 1) == suffix {
                print $2
                count++
            }
            END { if (count != 1) exit 1 }'
}
if ! APP_IDENTITY="$(find_identity codesigning 'Developer ID Application: ')"; then
    echo "Expected one valid Developer ID Application identity for APPLE_TEAM_ID, including its private key." >&2
    exit 1
fi
if ! INSTALLER_IDENTITY="$(find_identity basic 'Developer ID Installer: ')"; then
    echo "Expected one valid Developer ID Installer identity for APPLE_TEAM_ID, including its private key." >&2
    exit 1
fi

xcrun notarytool store-credentials "$NOTARY_PROFILE" \
    --apple-id "$APPLE_ID" --team-id "$APPLE_TEAM_ID" \
    --password "$APPLE_APP_SPECIFIC_PASSWORD" --keychain "$KEYCHAIN_PATH" --validate

{
    printf 'CROSSDESK_MACOS_KEYCHAIN=%s\n' "$KEYCHAIN_PATH"
    printf 'CROSSDESK_MACOS_SIGN_IDENTITY=%s\n' "$APP_IDENTITY"
    printf 'CROSSDESK_MACOS_INSTALLER_IDENTITY=%s\n' "$INSTALLER_IDENTITY"
} >> "$GITHUB_ENV"
# Keep notarization separate from packaging so CI can retain a signed package
# and the submission ID when Apple's processing exceeds the wait timeout.
printf 'notary_profile=%s\n' "$NOTARY_PROFILE" >> "$GITHUB_OUTPUT"
echo "Prepared Developer ID application and installer identities for team $APPLE_TEAM_ID."
