#!/usr/bin/env bash
# ====================================================================
# 免 Admin 安裝 Lima 到 ~/.local（按 guides/02-installation-and-hardening.md）
# 用法: ./scripts/install-lima.sh
# 可選環境變數: LIMA_VERSION (預設 2.3.0)
# ====================================================================
set -euo pipefail

LIMA_VERSION="${LIMA_VERSION:-2.3.0}"
# guides/02 官方 pinned SHA256（lima-2.3.0-Darwin-arm64.tar.gz）
PINNED_SHA256_ARM64="b7af444bd8f91d3c307477e562f2cf3bd7595d62b9429185e4fa841563578cfc"

ARCH="$(uname -m)"
case "$ARCH" in
  arm64)  ASSET="lima-${LIMA_VERSION}-Darwin-arm64.tar.gz" ;;
  x86_64) ASSET="lima-${LIMA_VERSION}-Darwin-x86_64.tar.gz" ;;
  *) echo "❌ 唔支援嘅架構: $ARCH（只支援 Mac）"; exit 1 ;;
esac

BASE_URL="https://github.com/lima-vm/lima/releases/download/v${LIMA_VERSION}"
BIN_DIR="$HOME/.local/bin"
INSTALL_DIR="$HOME/.local/lima-${LIMA_VERSION}"

echo "==> 建立目錄"
mkdir -p "$BIN_DIR" "$INSTALL_DIR" "$HOME/.lima/_templates" "$HOME/lima-shared"

TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT
cd "$TMP"

echo "==> 下載 $ASSET 同官方 SHA256SUMS"
curl -fL -o "$ASSET" "$BASE_URL/$ASSET"
curl -fL -o SHA256SUMS "$BASE_URL/SHA256SUMS"

echo "==> 校驗 Hash"
EXPECTED="$(grep "$ASSET" SHA256SUMS | awk '{print $1}')"
ACTUAL="$(shasum -a 256 "$ASSET" | awk '{print $1}')"
if [ -z "$EXPECTED" ]; then
  echo "❌ SHA256SUMS 入面搵唔到 $ASSET"
  exit 1
fi
if [ "$EXPECTED" != "$ACTUAL" ]; then
  echo "❌ Hash 唔一致！expected=$EXPECTED actual=$ACTUAL"
  exit 1
fi
echo "    SHA256 match: $ACTUAL"
if [ "$ARCH" = "arm64" ] && [ "$LIMA_VERSION" = "2.3.0" ] && [ "$ACTUAL" != "$PINNED_SHA256_ARM64" ]; then
  echo "❌ 唔符合 guides/02 官方 pinned hash！"
  exit 1
fi
[ "$ARCH" = "arm64" ] && [ "$LIMA_VERSION" = "2.3.0" ] && echo "    ✅ 符合指南 pinned hash"

echo "==> 解壓到 $INSTALL_DIR"
tar -xzf "$ASSET" -C "$INSTALL_DIR"
ln -sf "$INSTALL_DIR/bin/limactl" "$BIN_DIR/limactl"
ln -sf "$INSTALL_DIR/bin/lima" "$BIN_DIR/lima"

echo "==> 驗證"
"$BIN_DIR/limactl" --version

printf '\n✅ Lima 安裝完成\n'
printf '   記得載入 PATH: export PATH="$HOME/.local/bin:$PATH"\n'
printf '   下一步: ./scripts/create-vm.sh <vm-name>\n'
printf '   Cloudflare Tunnel VM: ./scripts/create-vm-ct.sh --help\n'
