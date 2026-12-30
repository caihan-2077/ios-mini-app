#!/usr/bin/env bash
# Build unsigned IPAs for the iPhone16,2 / 24A446 adapted Terminus on macOS.
# Requires Xcode with the iOS SDK. The resulting IPAs are unsigned and must be
# signed with your own certificate before installation on a device.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
OUT="${ROOT}/artifacts"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/terminus-adapt.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$OUT"

echo "==> $(xcodebuild -version | tr '\n' ' ')"

build_app() {
    local proj="$1" scheme="$2" name="$3" data="$4" app="$5"
    echo "==> Building ${name} (${scheme})"
    xcodebuild \
        -project "${ROOT}/${proj}" \
        -scheme "${scheme}" \
        -configuration Release \
        -sdk iphoneos \
        -destination 'generic/platform=iOS' \
        -derivedDataPath "${data}" \
        CODE_SIGNING_ALLOWED=NO \
        clean build
    rm -rf "${TMP}/${name}/Payload"
    mkdir -p "${TMP}/${name}/Payload"
    cp -R "${data}/Build/Products/Release-iphoneos/${app}" \
        "${TMP}/${name}/Payload/"
    ditto -c -k --sequesterRsrc --keepParent \
        "${TMP}/${name}/Payload" "${OUT}/${name}.ipa"
    echo "==> Wrote ${OUT}/${name}.ipa"
}

build_app "Terminus.xcodeproj" "Terminus" "Terminus-adapt" \
    "${TMP}/Terminus" "Terminus.app"
build_app "demo/Demo.xcodeproj" "Demo" "Demo-adapt" \
    "${TMP}/Demo" "Demo.app"

cat <<'EOF'

Build complete. These IPAs are UNSIGNED.
Sign with your own Apple Development certificate (e.g. AltStore / Sideloadly /
codesign -f -s "Apple Development: ...") before installing on your device.

Recommended verification order on iPhone16,2 / 24A446:
  1. --krw-self-test   (kernel read/write, already verified upstream)
  2. --legacy-probe    (read-only compatibility probe, new in this build)
  3. Documents/Demo.log contains both [Demo] and [rc] lines.
EOF
