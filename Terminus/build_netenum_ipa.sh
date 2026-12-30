#!/usr/bin/env bash
# Build an unsigned NetEnum IPA on macOS with Xcode + iOS SDK.
# The resulting IPA must be re-signed with your own Apple Development
# certificate (AltStore / Sideloadly / codesign) before installing.
set -euo pipefail

ROOT="$(cd "$(dirname "$0")" && pwd)"
OUT="${ROOT}/artifacts"
TMP="$(mktemp -d "${TMPDIR:-/tmp}/netenum.XXXXXX")"
trap 'rm -rf "$TMP"' EXIT
mkdir -p "$OUT"

echo "==> $(xcodebuild -version | tr '\n' ' ')"
echo "==> Building NetEnum"
xcodebuild \
    -project "${ROOT}/demo/NetEnum.xcodeproj" \
    -scheme "NetEnum" \
    -configuration Release \
    -sdk iphoneos \
    -destination 'generic/platform=iOS' \
    -derivedDataPath "${TMP}/Derived" \
    CODE_SIGNING_ALLOWED=NO \
    clean build

mkdir -p "${TMP}/Payload"
cp -R "${TMP}/Derived/Build/Products/Release-iphoneos/NetEnum.app" \
    "${TMP}/Payload/"
ditto -c -k --sequesterRsrc --keepParent \
    "${TMP}/Payload" "${OUT}/NetEnum-unsigned.ipa"
echo "==> Wrote ${OUT}/NetEnum-unsigned.ipa"

cat <<'EOF'

NetEnum is READ-ONLY: it uses krw_kreadbuf only, never writes kernel memory,
never installs exception ports and never touches SpringBoard.

Usage after signing and installing on iPhone16,2 / iOS 27.0.1 (24A446):
  1. Ensure the exact-build kernelcache is available:
     - cached at Library/Caches/Kernelcaches/kernelcache.iPhone16,2-24A446.im4p, or
     - first run has network access to api.appledb.dev + Apple CDN.
  2. Open NetEnum and tap "枚举连接".
  3. Diagnostics are written to Documents/NetEnum.log; exported CSV goes to
     Documents/connections.csv.
EOF
