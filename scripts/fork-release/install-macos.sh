#!/usr/bin/env bash
set -euo pipefail

REPO="${ORCA_RELEASE_REPO:-yudi-xiao/orca}"
DEFAULT_TAG="v1.4.300-youtrack-gitea-cert"
EXPECTED_AUTHORITY="Comilogic Dev"
EXPECTED_SHA256="9F:F2:57:C0:8D:45:47:99:16:0E:2E:FB:44:49:AE:46:2C:9D:99:7E:B8:20:31:A8:F7:86:E7:59:57:BD:88:F1"
EXPECTED_SHA1="C6659316D9689B034DBEB66AC23346BF82456C18"
APP_DEST="/Applications/Orca.app"
LOGIN_KEYCHAIN="${HOME}/Library/Keychains/login.keychain-db"

log() {
  printf '[orca-install] %s\n' "$*"
}

warn() {
  printf '[orca-install][WARN] %s\n' "$*" >&2
}

die() {
  printf '[orca-install][ERROR] %s\n' "$*" >&2
  exit 1
}

if [[ "$(uname -s)" != "Darwin" ]]; then
  die "This installer only supports macOS."
fi

if [[ "$(uname -m)" != "arm64" ]]; then
  warn "Detected architecture $(uname -m); this release provides Apple Silicon (arm64) builds."
fi

TAG="${1:-${ORCA_RELEASE_TAG:-$DEFAULT_TAG}}"
if [[ "$TAG" == "latest" ]]; then
  log "Resolving latest release tag from ${REPO}..."
  TAG="$(
    curl -fsSL -H "Accept: application/vnd.github+json" \
      "https://api.github.com/repos/${REPO}/releases/latest" \
      | sed -n 's/.*"tag_name":[[:space:]]*"\([^"]*\)".*/\1/p' | head -n 1
  )"
  [[ -n "$TAG" ]] || die "Failed to resolve latest release tag from GitHub API."
fi

VERSION="${TAG#v}"
DMG_NAME="orca-${VERSION}-macos-arm64.dmg"
DMG_URL="https://github.com/${REPO}/releases/download/${TAG}/${DMG_NAME}"

# Check if /Applications/Orca.app is currently running before replacing it.
if pgrep -f "${APP_DEST}/Contents/MacOS/Orca" >/dev/null 2>&1; then
  if [[ "${ORCA_FORCE_OVERWRITE:-0}" != "1" ]]; then
    die "检测到 ${APP_DEST} 正在运行。请先完全退出 Orca（Cmd+Q）后重新运行此安装命令（如需强制覆盖请设置 ORCA_FORCE_OVERWRITE=1）。"
  fi
  warn "检测到 ${APP_DEST} 正在运行，已按 ORCA_FORCE_OVERWRITE=1 继续覆盖安装。"
fi

TMP_DIR="$(mktemp -d "${TMPDIR:-/tmp}/orca-install.XXXXXX")"
MOUNT_DIR="${TMP_DIR}/mnt"
DMG_PATH="${TMP_DIR}/${DMG_NAME}"
CERT_PEM="${TMP_DIR}/comilogic-dev.pem"
STAGING_APP=""

cleanup() {
  if [[ -d "$MOUNT_DIR" ]] && mount | grep -Fq " on ${MOUNT_DIR} "; then
    hdiutil detach "$MOUNT_DIR" -force >/dev/null 2>&1 || true
  fi
  if [[ -n "$STAGING_APP" && -e "$STAGING_APP" ]]; then
    rm -rf "$STAGING_APP" >/dev/null 2>&1 || true
  fi
  rm -rf "$TMP_DIR" >/dev/null 2>&1 || true
}
trap cleanup EXIT

mkdir -p "$MOUNT_DIR"

log "正在下载 ${DMG_NAME} (${TAG})..."
if ! curl -fL --retry 3 --retry-delay 2 --progress-bar -o "$DMG_PATH" "$DMG_URL"; then
  log "直连默认文件名失败，尝试通过 GitHub Releases API 查找 arm64 DMG 资产..."
  API_URL="https://api.github.com/repos/${REPO}/releases/tags/${TAG}"
  RESOLVED_URL="$(
    curl -fsSL -H "Accept: application/vnd.github+json" "$API_URL" \
      | grep -Eo 'https://github\.com/[^"]+macos-arm64\.dmg' | head -n 1 || true
  )"
  [[ -n "$RESOLVED_URL" ]] || die "未在 Release ${TAG} 中找到 macos-arm64.dmg 资产。"
  DMG_URL="$RESOLVED_URL"
  DMG_PATH="${TMP_DIR}/$(basename "$DMG_URL")"
  curl -fL --retry 3 --retry-delay 2 --progress-bar -o "$DMG_PATH" "$DMG_URL"
fi

[[ -s "$DMG_PATH" ]] || die "下载的 DMG 文件为空：${DMG_PATH}"

log "正在挂载镜像..."
hdiutil attach -nobrowse -readonly -mountpoint "$MOUNT_DIR" "$DMG_PATH" >/dev/null
SRC_APP="${MOUNT_DIR}/Orca.app"
[[ -d "$SRC_APP" ]] || die "DMG 中未找到 Orca.app。"

log "正在安装 Orca.app 到 ${APP_DEST}..."
SUDO_PREFIX=()
if [[ ! -w "/Applications" ]] || { [[ -e "$APP_DEST" ]] && [[ ! -w "$APP_DEST" ]]; }; then
  SUDO_PREFIX=(sudo)
  log "写入 /Applications 需要管理员权限，可能会提示输入登录密码。"
fi

STAGING_APP="/Applications/.Orca.app.install.$$"
"${SUDO_PREFIX[@]}" rm -rf "$STAGING_APP"
"${SUDO_PREFIX[@]}" ditto "$SRC_APP" "$STAGING_APP"
"${SUDO_PREFIX[@]}" rm -rf "$APP_DEST"
"${SUDO_PREFIX[@]}" mv "$STAGING_APP" "$APP_DEST"
STAGING_APP=""

log "正在清理隔离属性 (xattr -cr)..."
"${SUDO_PREFIX[@]}" xattr -cr "$APP_DEST"

log "正在校验代码签名 (${EXPECTED_AUTHORITY})..."
SIGN_INFO="$(codesign -dv "$APP_DEST" 2>&1)"
printf '%s\n' "$SIGN_INFO"
if ! printf '%s\n' "$SIGN_INFO" | grep -Fq "Authority=${EXPECTED_AUTHORITY}"; then
  die "代码签名校验失败：未检测到 Authority=${EXPECTED_AUTHORITY}。"
fi
if printf '%s\n' "$SIGN_INFO" | grep -Fq "Signature=adhoc"; then
  die "代码签名校验失败：应用仍为 ad-hoc 签名。"
fi
codesign --verify --deep --strict "$APP_DEST"
log "代码签名与完整性校验通过。"

# Write embedded public certificate PEM (public cert only, no private key).
cat > "$CERT_PEM" <<'EOF'
-----BEGIN CERTIFICATE-----
MIIFXjCCA0agAwIBAgIUH8GMJ/hh3lP1FHYhl3sEqOrth5EwDQYJKoZIhvcNAQEL
BQAwLDEWMBQGA1UEAwwNQ29taWxvZ2ljIERldjESMBAGA1UECgwJQ29taWxvZ2lj
MB4XDTI2MTIwOTA1MTIxNFoXDTM2MTIwNjA1MTIxNFowLDEWMBQGA1UEAwwNQ29t
aWxvZ2ljIERldjESMBAGA1UECgwJQ29taWxvZ2ljMIICIjANBgkqhkiG9w0BAQEF
AAOCAg8AMIICCgKCAgEA75lPz/QutBzRIuCtNqhcdh/KPQjtWQlgvjRwPCCo+cI+
VZj9GWuxAux4qhZV1ZTInthR6P30GwU7fRBWfLtIonbCXKaKuVZ64u2TuA9WPpJn
zBOSJa5l3k2P4WpEKCvCEmEY9QxAeaUjln15t6btcsrJ7K7li4ekGzaDX2z7fHmJ
A8zOCpUNOM5xwhnaXbc/cPR9G5dxVLHAgB4ofdg0/G8nKlMVCy1pAdc9sT4PYv+r
Ui6gaVE+7ptphXqgYpj5a4O4lUldU4Wn1+cfLQ2v6Id7yxszNNANtG/fa88Va6ic
auwSpwOFOT5eK3CV/OlO7FUKw3tqdEB9Rwh4Jo3JctfTsOSGuT7gtIuIDO96wkbi
mTHP5VrYEhBNLHBR+Frf+I/cTbxJmZhjGcAK4yT5kROipANWziqr1U6DJ0gAN10X
rX3P1m5NzA6ibp2RIL+W2/jqOe/QlEvM2bXL6qsi3f1H1Whc4QuZ7G7azqhomzwO
1VBzpdGK2O13WkkSNzKWUhPk5XvaqZAiRPYj4DHxTJ6T8gJQjIVM7e+pD2weohyh
WeCbXZI7uydSOT3N00/2ssK1LncQ1Ubj9ikFi2MIph25y0W+qSHacns5fJHgd67/
flIkVPMSbtiWPqKuEzfWYMmLS/J+lbEMJn4rnK19Ly7S0rHwJGxiUFdnwSR1OnEC
AwEAAaN4MHYwDAYDVR0TAQH/BAIwADAOBgNVHQ8BAf8EBAMCB4AwFgYDVR0lAQH/
BAwwCgYIKwYBBQUHAwMwHQYDVR0OBBYEFILtZh2DojmwOfs3v0DGJiyPJqI+MB8G
A1UdIwQYMBaAFILtZh2DojmwOfs3v0DGJiyPJqI+MA0GCSqGSIb3DQEBCwUAA4IC
AQCxEK0/LGNlEkIvE9DrHqn7o7PzrBWUipr+ZnuM1xnCMUOqW5Y7cn40CWBCV5PH
bsNyWXO233FxnzQK6i16YjUGIMlW3Nq7JHGIx9vcLnuwCb3FEWWG0sVuihS65ftu
vFgNHYph4IzdkQIiOgN79aqI1OKzOprdqHivVy98nqABd/uL93+6/vrOj4q7xcfQ
0A2CUfOumur1/tikeUcF1d3uT+NZLy/2aqibgft5HXBtlT5+YTBHAPkEAjH6QPhQ
Wyad0v5whR30n0OX72eLSJ4w5TIRLxJKacLheKRCPN6YGBep57YaTi8HiWM0fIWe
tDkEMS1CIuthcmYpxBE9FKCh96P8G5W7EDnV8KTml9nTMc7xdhIi5LuruWEHfCFq
i6H6aLRjoUc8rxNIjmPu3Gha97OmWulCYfc05n0vZjppoJYQ12hyIOk52GlxLjn4
jgFA51EYsd4y7zlXJKivjqavynbaolOTuMp07SCBdUvCSfFfHu0CbD5S5PBPoL32
4AxgUQNJ1cFRt+PW/fdZ9Uq2N+lu7qjImB0gnbgBw8lVVBdQQPRAh9xkGykhBBE8
bXPd2B7X2atggsjUOzPDM9hKc51MsbyO46mHDwvww14FCIbcEmJDdfxLnHLBFD++
217Q23Q/iamMVw56cOO9N48Z/VwJCYst4SlR7skhW3dqLg==
-----END CERTIFICATE-----
EOF

ACTUAL_FP="$(openssl x509 -in "$CERT_PEM" -noout -fingerprint -sha256 | sed 's/.*=//')"
if [[ "$ACTUAL_FP" != "$EXPECTED_SHA256" ]]; then
  warn "内嵌证书指纹不匹配 (${ACTUAL_FP})，跳过钥匙串信任步骤。"
elif [[ "${ORCA_SKIP_CERT_TRUST:-0}" == "1" ]]; then
  log "已按 ORCA_SKIP_CERT_TRUST=1 跳过证书信任。"
else
  ALREADY_TRUSTED=0
  if security dump-trust-settings 2>/dev/null | grep -Fq "$EXPECTED_AUTHORITY"; then
    ALREADY_TRUSTED=1
  fi

  if [[ "$ALREADY_TRUSTED" == "1" ]]; then
    log "钥匙串已信任 ${EXPECTED_AUTHORITY} 证书，无需重复添加。"
  elif [[ -f "$LOGIN_KEYCHAIN" ]]; then
    log "正在将 ${EXPECTED_AUTHORITY} 证书加入登录钥匙串代码签名信任（用于保留 Keychain / safeStorage，可能会弹出系统授权确认）..."
    if security add-trusted-cert -r trustRoot -p codeSign -k "$LOGIN_KEYCHAIN" "$CERT_PEM"; then
      log "已将 ${EXPECTED_AUTHORITY} (${EXPECTED_SHA1}) 设为代码签名受信任根证书。"
    else
      warn "自动信任证书未完成（可能取消了系统弹窗或处于无界面会话），但这不影响 Orca 安装与启动。"
      warn "如需后续手动信任，可下载 comilogic-dev.cer 后运行："
      warn "  security add-trusted-cert -r trustRoot -p codeSign -k \"\$HOME/Library/Keychains/login.keychain-db\" comilogic-dev.cer"
    fi
  else
    warn "未找到登录钥匙串 ${LOGIN_KEYCHAIN}，跳过自动信任证书。"
  fi
fi

log "安装完成！版本 ${TAG} 已安装到 ${APP_DEST}。"
log "现在可从“应用程序”打开 Orca，或在终端运行：open -a Orca"
