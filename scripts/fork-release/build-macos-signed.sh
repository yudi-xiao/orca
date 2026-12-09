#!/usr/bin/env bash
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/../.." && pwd)"
cd "$ROOT_DIR"

export ORCA_BACKGROUND_LAUNCH=1

CERT_DIR="${COMILOGIC_CODESIGN_DIR:-$HOME/.config/comilogic-codesign}"
P12_PATH="${COMILOGIC_P12_PATH:-$CERT_DIR/comilogic-dev.p12}"
PASS_FILE="${COMILOGIC_PASS_FILE:-$CERT_DIR/p12.pass}"
SIGN_IDENTITY="${COMILOGIC_SIGN_IDENTITY:-C6659316D9689B034DBEB66AC23346BF82456C18}"
EXPECTED_AUTHORITY="${COMILOGIC_SIGN_AUTHORITY:-Comilogic Dev}"
SKIP_BUILD=0

for arg in "$@"; do
  case "$arg" in
    --skip-build)
      SKIP_BUILD=1
      ;;
    *)
      printf '[build-macos-signed][ERROR] Unknown argument: %s\n' "$arg" >&2
      exit 1
      ;;
  esac
done

log() {
  printf '[build-macos-signed] %s\n' "$*"
}

die() {
  printf '[build-macos-signed][ERROR] %s\n' "$*" >&2
  exit 1
}

[[ "$(uname -s)" == "Darwin" ]] || die "macOS signing build must run on macOS."
[[ -f "$P12_PATH" ]] || die "Missing PKCS#12 identity at ${P12_PATH}."
[[ -f "$PASS_FILE" ]] || die "Missing password file at ${PASS_FILE}."

VERSION="$(node -p "require('./package.json').version")"
COMMIT_SHA="$(git rev-parse --short=12 HEAD)"
APP_PATH="${ROOT_DIR}/dist/mac-arm64/Orca.app"
DMG_NAME="orca-${VERSION}-macos-arm64.dmg"
DMG_OUT="${ROOT_DIR}/dist/${DMG_NAME}"

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/comilogic-mac-sign.XXXXXX")"
TMP_KC="${TMP_DIR}/comilogic-sign.keychain-db"
DMG_STAGE="${TMP_DIR}/dmg-stage"

cleanup() {
  security delete-keychain "$TMP_KC" >/dev/null 2>&1 || true
  rm -rf "$TMP_DIR" >/dev/null 2>&1 || true
}
trap cleanup EXIT

log "Setting up ephemeral signing keychain for ${EXPECTED_AUTHORITY} (${SIGN_IDENTITY})..."
KC_PASS="$(openssl rand -hex 24)"
# Disable command tracing while handling credential material.
set +x
P12_PASS="$(tr -d '\r\n' < "$PASS_FILE")"
[[ -n "$P12_PASS" ]] || die "Password file ${PASS_FILE} is empty."

security create-keychain -p "$KC_PASS" "$TMP_KC"
security set-keychain-settings -lut 7200 "$TMP_KC"
security unlock-keychain -p "$KC_PASS" "$TMP_KC"
security import "$P12_PATH" -k "$TMP_KC" -P "$P12_PASS" -T /usr/bin/codesign -A >/dev/null
unset P12_PASS
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$KC_PASS" "$TMP_KC" >/dev/null
unset KC_PASS

if ! security find-identity -p codesigning "$TMP_KC" | grep -Fq "$SIGN_IDENTITY"; then
  die "Identity ${SIGN_IDENTITY} not found in ephemeral keychain."
fi

if [[ "$SKIP_BUILD" == "0" ]]; then
  log "Building release desktop/native/CLI/web assets for v${VERSION} (${COMMIT_SHA})..."
  pnpm run build:release
  pnpm run ensure:electron-runtime
else
  log "Skipping asset build (--skip-build); reusing existing out/ and native outputs."
fi

log "Packaging dist/mac-arm64/Orca.app (signing standalone helpers with ${EXPECTED_AUTHORITY})..."
rm -rf "${ROOT_DIR}/dist/mac-arm64" "$DMG_OUT"
CSC_IDENTITY_AUTO_DISCOVERY=false \
  CSC_NAME="$SIGN_IDENTITY" \
  ORCA_MAC_SIGN_KEYCHAIN="$TMP_KC" \
  ORCA_BUILD_COMMIT="$COMMIT_SHA" \
  pnpm exec electron-builder --config config/electron-builder.config.cjs --mac --arm64 --dir --publish never

[[ -d "$APP_PATH" ]] || die "Expected packaged app at ${APP_PATH}."

log "Signing Orca.app and nested frameworks/helpers with @electron/osx-sign (${EXPECTED_AUTHORITY})..."
SIGN_APP_PATH="$APP_PATH" \
  SIGN_IDENTITY="$SIGN_IDENTITY" \
  SIGN_KEYCHAIN="$TMP_KC" \
  ROOT_DIR="$ROOT_DIR" \
  node --input-type=module <<'NODE'
import { createRequire } from 'node:module'
import { resolve } from 'node:path'
import { sign } from '@electron/osx-sign'

const require = createRequire(import.meta.url)
const rootDir = process.env.ROOT_DIR
const ebConfig = require(resolve(rootDir, 'config/electron-builder.config.cjs'))
const signIgnore = [
  ...(ebConfig.mac?.signIgnore ?? []).map((entry) =>
    entry instanceof RegExp ? entry : new RegExp(entry)
  ),
  // Static web assets are sealed by the outer bundle's CodeResources and do not need individual signatures.
  /\/Contents\/Resources\/app\.asar\.unpacked\/out\/(?:renderer|mobile-web)\//
]
const defaultEntitlements = resolve(rootDir, 'resources/build/entitlements.mac.plist')
const iosSimulatorHelperPaths = [
  '/node_modules/serve-sim/dist/simduo/serve-sim-duo-hid',
  '/node_modules/serve-sim/dist/simax/serve-sim-ax-settings'
]

const started = performance.now()
await sign({
  app: process.env.SIGN_APP_PATH,
  identity: process.env.SIGN_IDENTITY,
  identityValidation: false,
  keychain: process.env.SIGN_KEYCHAIN,
  platform: 'darwin',
  preAutoEntitlements: false,
  preEmbedProvisioningProfile: false,
  batchCodesignCalls: true,
  ignore: signIgnore,
  optionsForFile: (filePath) => {
    if (iosSimulatorHelperPaths.some((helperPath) => filePath.endsWith(helperPath))) {
      return {
        entitlements: ['com.apple.security.cs.allow-dyld-environment-variables'],
        hardenedRuntime: false,
        timestamp: 'none'
      }
    }
    return {
      entitlements: defaultEntitlements,
      hardenedRuntime: false,
      timestamp: 'none'
    }
  }
})
console.log(`[build-macos-signed] @electron/osx-sign completed in ${Math.round(performance.now() - started)}ms`)
NODE

log "Verifying Orca.app code signature..."
codesign --verify --deep --strict --verbose=2 "$APP_PATH"
APP_SIGN_INFO="$(codesign -dvv "$APP_PATH" 2>&1)"
printf '%s\n' "$APP_SIGN_INFO"
printf '%s\n' "$APP_SIGN_INFO" | grep -Fq "Authority=${EXPECTED_AUTHORITY}" \
  || die "Orca.app missing Authority=${EXPECTED_AUTHORITY}."
if printf '%s\n' "$APP_SIGN_INFO" | grep -Fq "Signature=adhoc"; then
  die "Orca.app is still ad-hoc signed."
fi

for nested in \
  "${APP_PATH}/Contents/Frameworks/Orca Helper.app" \
  "${APP_PATH}/Contents/Resources/Orca Computer Use.app" \
  "${APP_PATH}/Contents/Resources/Orca Menu Bar.app" \
  "${APP_PATH}/Contents/Helpers/Orca Agents.app"; do
  if [[ -d "$nested" ]]; then
    NESTED_INFO="$(codesign -dvv "$nested" 2>&1)"
    printf '%s\n' "$NESTED_INFO" | grep -Fq "Authority=${EXPECTED_AUTHORITY}" \
      || die "Nested bundle missing Authority=${EXPECTED_AUTHORITY}: ${nested}"
  fi
done
log "All checked nested bundles carry Authority=${EXPECTED_AUTHORITY}."

log "Creating ULFO DMG ${DMG_OUT}..."
mkdir -p "$DMG_STAGE"
ditto "$APP_PATH" "${DMG_STAGE}/Orca.app"
ln -s /Applications "${DMG_STAGE}/Applications"
hdiutil create \
  -volname "Orca ${VERSION}" \
  -srcfolder "$DMG_STAGE" \
  -ov \
  -format ULFO \
  "$DMG_OUT"

log "Signing DMG with ${EXPECTED_AUTHORITY}..."
codesign --force --keychain "$TMP_KC" --sign "$SIGN_IDENTITY" "$DMG_OUT"
codesign --verify --verbose=2 "$DMG_OUT"
DMG_SIGN_INFO="$(codesign -dvv "$DMG_OUT" 2>&1)"
printf '%s\n' "$DMG_SIGN_INFO"
printf '%s\n' "$DMG_SIGN_INFO" | grep -Fq "Authority=${EXPECTED_AUTHORITY}" \
  || die "DMG missing Authority=${EXPECTED_AUTHORITY}."

log "Verifying DMG image integrity with hdiutil verify..."
hdiutil verify "$DMG_OUT"

DMG_SIZE="$(stat -f%z "$DMG_OUT")"
DMG_SHA256="$(shasum -a 256 "$DMG_OUT" | awk '{print $1}')"
log "Done: ${DMG_OUT} (${DMG_SIZE} bytes, sha256=${DMG_SHA256})"
