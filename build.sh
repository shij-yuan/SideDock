#!/bin/bash
set -euo pipefail

usage() {
    cat <<'EOF'
Usage: ./build.sh [--distribute]

Builds SideDock.app and build/SideDock.dmg.

Options:
  --distribute   Build a release-ready DMG. Requires Developer ID signing and notarization credentials.

Environment:
  CODESIGN_IDENTITY            Developer ID Application identity used for release signing
  ENTITLEMENTS_FILE            Optional entitlements path (default: SlidePanel/SideDock.entitlements)
  NOTARYTOOL_PROFILE           notarytool keychain profile name for notarization
  NOTARYTOOL_APPLE_ID          Apple ID for notarization if not using NOTARYTOOL_PROFILE
  NOTARYTOOL_TEAM_ID           Apple Developer Team ID for notarization
  NOTARYTOOL_PASSWORD          App-specific password for notarization
EOF
}

MODE="local"

for arg in "$@"; do
    case "$arg" in
        --distribute)
            MODE="distribute"
            ;;
        -h|--help)
            usage
            exit 0
            ;;
        *)
            echo "Unknown argument: $arg" >&2
            usage >&2
            exit 1
            ;;
    esac
done

SDK="$(xcrun --show-sdk-path)"
DEPLOY_TARGET="13.0"
APP_NAME="SideDock"
BUNDLE="${APP_NAME}.app"
SRC_DIR="SlidePanel"
BUILD_DIR="build"
EXECUTABLE_PATH="${BUILD_DIR}/${APP_NAME}"
DMG_PATH="${BUILD_DIR}/${APP_NAME}.dmg"
DMG_STAGING_DIR="${BUILD_DIR}/dmg-root"
MODULE_CACHE_DIR="${BUILD_DIR}/module-cache"
ACTOOL_INFO_PLIST="${BUILD_DIR}/actool-info.plist"
ENTITLEMENTS_FILE="${ENTITLEMENTS_FILE:-${SRC_DIR}/SideDock.entitlements}"
CODESIGN_IDENTITY="${CODESIGN_IDENTITY:-}"
NOTARYTOOL_PROFILE="${NOTARYTOOL_PROFILE:-}"
NOTARYTOOL_APPLE_ID="${NOTARYTOOL_APPLE_ID:-}"
NOTARYTOOL_TEAM_ID="${NOTARYTOOL_TEAM_ID:-}"
NOTARYTOOL_PASSWORD="${NOTARYTOOL_PASSWORD:-}"

log() {
    echo "==> $*"
}

warn() {
    echo "warning: $*" >&2
}

require_distribution_credentials() {
    if [[ -z "$CODESIGN_IDENTITY" ]]; then
        echo "Distribution builds require CODESIGN_IDENTITY to be set to a Developer ID Application identity." >&2
        exit 1
    fi

    if [[ -n "$NOTARYTOOL_PROFILE" ]]; then
        return
    fi

    if [[ -n "$NOTARYTOOL_APPLE_ID" && -n "$NOTARYTOOL_TEAM_ID" && -n "$NOTARYTOOL_PASSWORD" ]]; then
        return
    fi

    cat >&2 <<'EOF'
Distribution builds require notarization credentials.
Set NOTARYTOOL_PROFILE, or set all three of:
  NOTARYTOOL_APPLE_ID
  NOTARYTOOL_TEAM_ID
  NOTARYTOOL_PASSWORD
EOF
    exit 1
}

notarytool_args() {
    if [[ -n "$NOTARYTOOL_PROFILE" ]]; then
        printf -- '--keychain-profile\0%s\0' "$NOTARYTOOL_PROFILE"
    else
        printf -- '--apple-id\0%s\0--team-id\0%s\0--password\0%s\0' \
            "$NOTARYTOOL_APPLE_ID" \
            "$NOTARYTOOL_TEAM_ID" \
            "$NOTARYTOOL_PASSWORD"
    fi
}

prepare_build_dirs() {
    rm -rf "$BUILD_DIR" "$BUNDLE" "SlidePanel.app"
    mkdir -p "$BUILD_DIR" "$MODULE_CACHE_DIR"
}

compile_binary() {
    log "Compiling ${APP_NAME}..."

    swiftc \
        -module-cache-path "$MODULE_CACHE_DIR" \
        -target arm64-apple-macos"${DEPLOY_TARGET}" \
        -sdk "${SDK}" \
        -framework AppKit \
        -framework WebKit \
        -framework Carbon \
        -framework Security \
        -lsqlite3 \
        -parse-as-library \
        -O \
        -o "$EXECUTABLE_PATH" \
        ${SRC_DIR}/*.swift
}

create_bundle() {
    log "Creating app bundle..."

    mkdir -p "${BUNDLE}/Contents/MacOS"
    mkdir -p "${BUNDLE}/Contents/Resources"

    cp "$EXECUTABLE_PATH" "${BUNDLE}/Contents/MacOS/"

    sed \
        -e "s/\$(EXECUTABLE_NAME)/${APP_NAME}/g" \
        -e "s/\$(PRODUCT_BUNDLE_IDENTIFIER)/com.sidedock.app/g" \
        -e "s/\$(MACOSX_DEPLOYMENT_TARGET)/${DEPLOY_TARGET}/g" \
        "${SRC_DIR}/Info.plist" > "${BUNDLE}/Contents/Info.plist"

    log "Compiling asset catalog..."
    xcrun actool "${SRC_DIR}/Assets.xcassets" \
        --compile "${BUNDLE}/Contents/Resources" \
        --platform macosx \
        --minimum-deployment-target "${DEPLOY_TARGET}" \
        --app-icon AppIcon \
        --accent-color AccentColor \
        --output-partial-info-plist "$ACTOOL_INFO_PLIST"
}

sign_app() {
    if [[ -n "$CODESIGN_IDENTITY" ]]; then
        log "Signing app with Developer ID identity..."
        codesign \
            --force \
            --timestamp \
            --options runtime \
            --entitlements "$ENTITLEMENTS_FILE" \
            --sign "$CODESIGN_IDENTITY" \
            "$BUNDLE"
    else
        log "Signing app with ad-hoc identity for local use..."
        codesign \
            --force \
            --entitlements "$ENTITLEMENTS_FILE" \
            --sign - \
            "$BUNDLE"
        warn "Built with ad-hoc signing only. This app/dmg is not suitable for external distribution."
    fi

    codesign --verify --strict --verbose=2 "$BUNDLE"
}

create_dmg() {
    log "Creating DMG..."

    rm -rf "$DMG_STAGING_DIR" "$DMG_PATH"
    mkdir -p "$DMG_STAGING_DIR"

    ditto "$BUNDLE" "${DMG_STAGING_DIR}/${BUNDLE}"
    ln -s /Applications "${DMG_STAGING_DIR}/Applications"

    hdiutil create \
        -volname "$APP_NAME" \
        -srcfolder "$DMG_STAGING_DIR" \
        -fs HFS+ \
        -format UDZO \
        -ov \
        "$DMG_PATH"

    rm -rf "$DMG_STAGING_DIR"
}

sign_dmg() {
    if [[ -z "$CODESIGN_IDENTITY" ]]; then
        return
    fi

    log "Signing DMG..."
    codesign --force --timestamp --sign "$CODESIGN_IDENTITY" "$DMG_PATH"
    codesign --verify --verbose=2 "$DMG_PATH"
}

notarize_dmg() {
    if [[ "$MODE" != "distribute" ]]; then
        return
    fi

    log "Submitting DMG for notarization..."
    local -a args=()
    while IFS= read -r -d '' item; do
        args+=("$item")
    done < <(notarytool_args)

    xcrun notarytool submit "$DMG_PATH" "${args[@]}" --wait

    log "Stapling notarization ticket..."
    xcrun stapler staple "$DMG_PATH"
    spctl -a -vvv -t open "$DMG_PATH"
}

print_summary() {
    log "Done"
    echo "   App: ${BUNDLE}"
    echo "   DMG: ${DMG_PATH}"
    if [[ "$MODE" == "distribute" ]]; then
        echo "   Distribution mode: notarized release DMG"
    else
        echo "   Distribution mode: local build"
        echo "   Run with: open ${BUNDLE}"
    fi
}

if [[ "$MODE" == "distribute" ]]; then
    require_distribution_credentials
fi

prepare_build_dirs
compile_binary
create_bundle
sign_app
create_dmg
sign_dmg
notarize_dmg
print_summary
