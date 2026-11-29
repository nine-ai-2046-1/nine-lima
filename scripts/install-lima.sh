#!/usr/bin/env bash
# ====================================================================
# 免 Admin 安裝 Lima 到 ~/.local（按 docs/*/developer-guide.md）
# 用法: ./scripts/install-lima.sh
# 可選環境變數: LIMA_VERSION (預設 2.3.0)
#
# 安全：每個架構都用 hardcoded SHA256 pin，唔信同一個來源嘅 SHA256SUMS。
# 換版本時必須同時更新 PINNED_SHA256_ARM64 / PINNED_SHA256_X86_64。
# ====================================================================
set -euo pipefail

LIMA_VERSION="${LIMA_VERSION:-2.3.0}"

# Pinned digests for lima-${LIMA_VERSION}-Darwin-<arch>.tar.gz
# Source: official release SHA256SUMS for v2.3.0 (verified 2026-11-29).
PINNED_SHA256_ARM64="b7af444bd8f91d3c307477e562f2cf3bd7595d62b9429185e4fa841563578cfc"
PINNED_SHA256_X86_64="d58bc7d6b8158d638720d8c8fdb17eb58527dfead6a29a5b60f48a35ee4a65a6"

if [ "$(uname -s)" != "Darwin" ]; then
  echo "❌ 只支援 macOS（Lima 用 Apple Virtualization.framework）"
  exit 1
fi

ARCH="$(uname -m)"
case "$ARCH" in
  arm64)
    ASSET="lima-${LIMA_VERSION}-Darwin-arm64.tar.gz"
    PINNED="$PINNED_SHA256_ARM64"
    ;;
  x86_64)
    ASSET="lima-${LIMA_VERSION}-Darwin-x86_64.tar.gz"
    PINNED="$PINNED_SHA256_X86_64"
    ;;
  *) echo "❌ 唔支援嘅架構: $ARCH（只支援 arm64 / x86_64）"; exit 1 ;;
esac

BASE_URL="https://github.com/lima-vm/lima/releases/download/v${LIMA_VERSION}"
BIN_DIR="$HOME/.local/bin"
INSTALL_DIR="$HOME/.local/lima-${LIMA_VERSION}"

echo "==> 建立目錄"
mkdir -p "$BIN_DIR" "$INSTALL_DIR" "$HOME/.lima/_templates" "$HOME/lima-shared"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
cd "$TMP"

echo "==> 下載 $ASSET"
curl -fL --retry 3 -o "$ASSET" "$BASE_URL/$ASSET"
curl -fL --retry 3 -o SHA256SUMS "$BASE_URL/SHA256SUMS"

echo "==> 校驗 Hash（hardcoded pin）"
ACTUAL="$(shasum -a 256 "$ASSET" | awk '{print $1}')"
if [ "$ACTUAL" != "$PINNED" ]; then
  echo "❌ Hash 唔一致！"
  echo "   expected(pin)=$PINNED"
  echo "   actual       =$ACTUAL"
  exit 1
fi
echo "    ✅ SHA256 match: $ACTUAL"

echo "==> 交叉核對官方 SHA256SUMS（僅作參考，pin 為準）"
EXPECTED="$(grep "$ASSET" SHA256SUMS | awk '{print $1}')"
if [ -n "$EXPECTED" ] && [ "$EXPECTED" != "$PINNED" ]; then
  echo "⚠️  官方 SHA256SUMS 同 pin 唔一致 — 拒絕繼續（可能版本被替換）"
  echo "   sums=$EXPECTED pin=$PINNED"
  exit 1
fi

echo "==> 解壓到 $INSTALL_DIR"
tar -xzf "$ASSET" -C "$INSTALL_DIR"
ln -sf "$INSTALL_DIR/bin/limactl" "$BIN_DIR/limactl"
ln -sf "$INSTALL_DIR/bin/lima" "$BIN_DIR/lima"

echo "==> 驗證"
"$BIN_DIR/limactl" --version

printf '\n✅ Lima 安裝完成\n'
printf '   記得載入 PATH: export PATH="$HOME/.local/bin:$PATH"\n'
printf '   下一步: ./scripts/create-vm.sh <vm-name>\n'
