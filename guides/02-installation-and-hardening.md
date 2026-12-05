# 02 - 免 Admin 安裝與超高安全加固實踐

> 本文件記錄點樣喺完全**冇 Admin / Root 權限**嘅 macOS 上，從官方二進制包部署 Lima，並利用自定義模板建立一個具備「最高安全標準」嘅 Ubuntu VM。

---

## 一、 安裝步驟（免 Admin 部署）

### 1. 建立個人專屬目錄
```bash
mkdir -p ~/.local/bin ~/.local/lima-2.3.0 ~/.lima/_templates ~/lima-shared
```

### 2. 下載官方 Release 與校驗 Hash
```bash
cd /tmp
# 下載 Lima v2.3.0 Darwin arm64 官方發行包
curl -fL -o lima.tar.gz https://github.com/lima-vm/lima/releases/download/v2.3.0/lima-2.3.0-Darwin-arm64.tar.gz

# 下載官方 SHA256SUMS 並進行校驗
curl -fL -o SHA256SUMS https://github.com/lima-vm/lima/releases/download/v2.3.0/SHA256SUMS
grep 'lima-2.3.0-Darwin-arm64.tar.gz' SHA256SUMS
shasum -a 256 lima.tar.gz
```
> **安全驗證標準**：計算得出之 Hash 值必須與官方公開之 `b7af444bd8f91d3c307477e562f2cf3bd7595d62b9429185e4fa841563578cfc` 完全一致！

### 3. 解壓並軟連結至 `PATH`
```bash
# 解壓到用戶本地目錄
tar -xzf lima.tar.gz -C ~/.local/lima-2.3.0

# 建立軟連結
ln -sf ~/.local/lima-2.3.0/bin/limactl ~/.local/bin/limactl
ln -sf ~/.local/lima-2.3.0/bin/lima ~/.local/bin/lima

# 驗證安裝
export PATH="$HOME/.local/bin:$PATH"
limactl --version
# 輸出：limactl version 2.3.0
```

---

## 二、 超高加固模板配置 (`hardened.yaml`)

加固配置文件存放於 `~/.lima/_templates/hardened.yaml`：

```yaml
# ==================================================================== #
# HARDENED Lima template — "預設全封鎖，遇到阻礙先逐樣解鎖"
# ==================================================================== #

minimumLimaVersion: 2.0.0

# 1. 基礎映像：官方 Canonical 雲映像，受官方簽名認證
base:
  - template:_images/ubuntu

# 2. 虛擬化驅動：Apple 原生 Virtualization.framework
# 徹底避開 QEMU 模擬器及其相關 CVE
vmType: vz

# 3. 網絡隔離：停用所有外部網橋 (vmnet / socket_vmnet)
# 僅採用用戶模式 NAT，只允許出站請求，無入站路徑，無公網 IP
networks: []

networkOpts:
  # 嚴格隔離（NIN-273 起為預設）：Guest 碰唔到 Mac 嘅127.0.0.1服務，
  # 亦經唔到 gateway（192.168.5.2）去任何 host port —— 審計 F-05 嘅
  # 橫向移動面全部封死。
  # 本機 Clash 代理改經 ssh -R 窄路（port 由 --proxy 指定，冇預設值）：
  # guest 只可達自己127.0.0.1:<port> → host 過濾 relay(7891) → Clash(<port>)。
  # 見 scripts/proxy.sh（lima-cli create-vm --proxy <port> 處理，唔會探測）。
  hostLoopback: false

# 4. 存儲隔離：僅掛載單一指定資料夾，且強制唯讀
# NIN-265: virtiofs is explicit so SSHFS/9p/gvproxy mount fallback is rejected.
mountType: virtiofs
mounts:
  - location: "~/lima-shared"
    writable: false

# 5. SSH 加固
ssh:
  localPort: 0             # 自動挑選隨機端口，僅綁定 127.0.0.1
  forwardAgent: false      # 嚴禁將 Mac 的 SSH Agent 洩漏入 VM
  forwardX11: false        # 停用 X11 轉發
  loadDotSSHPubKeys: false # 嚴禁讀取主機 ~/.ssh 目錄

# 6. 容器引擎精簡：關閉 containerd，縮減攻擊面
containerd:
  user: false
  system: false

# 7. 自動安全更新：開機自動 apt upgrade
upgradePackages: true

# 8. 官方工具自動 Provisioning
provision:
  - mode: system
    script: |
      #!/bin/bash
      set -eux
      export DEBIAN_FRONTEND=noninteractive
      apt-get update -q
      # 只從 Ubuntu 官方簽名源安裝 Node.js 與 npm（不使用 curl|bash 第三方腳本）
      apt-get install -y -q nodejs npm ca-certificates
```

### 啟動加固 VM（NIN-291：用 `start-vm`，唔使記 limactl）
```bash
# 首次建立（create-vm：安裝模板 → 建立/啟動 → 驗證）
lima-cli create-vm <name> [--proxy <port>]

# 之後每次啟動已存在嘅 VM — 文件記載嘅標準啟動方式（Decision NIN-291 #4）
lima-cli start-vm <name> [--proxy <port>]
```

> `--proxy <port>` (integer 1–65535, **no default, never auto-detected** —
> Decision 2026-12-02): all guest outbound goes through that host port via
> the NIN-273 narrow path; omit it for direct network, and any stale guest
> proxy config is cleared. An invalid port fails with a clear error BEFORE
> any side effect (never half-configured).
> `start-vm` only starts EXISTING VMs; create new ones with `create-vm`.
> A bare `limactl start` bypasses marker management (see the D-004 residual
> in decisions.md) and is NOT the supported way to start these VMs.
> `lima-cli start <name>` is only that thin `limactl start`. It does not run
> marker → ensure → converge → sync-env. The nine-lima start remains
> `lima-cli start-vm`. Everyday stop / shell / list go through
> `lima-cli stop|shell|list`. Official `lima` is unchanged: `lima stop` still
> does not stop a VM.

### Tailscale installation, autostart, and optional authentication

Every VM created from the current template installs `tailscale` from the
Tailscale **signed official apt repository** (not `install.sh | sh`) and runs
`systemctl enable --now tailscaled`. This is also converged on reprovision. If
`--proxy <port>` is selected, the guest marker configures a systemd drop-in so
`tailscaled` uses the same proxy path as apt; a system service does not inherit
`/etc/environment` automatically.

Supply an auth key only when authentication is wanted. The recommended form
keeps the key out of arguments and shell history:

```bash
read -r -s -p 'Tailscale one-time auth key: ' TS_AUTH_KEY
printf '%s' "$TS_AUTH_KEY" | lima-cli create-vm <name> --proxy 9999 \
  --tailscale-auth-key-stdin
unset TS_AUTH_KEY
printf '\n'
```

A protected file is also supported with `--tailscale-auth-key-file PATH`.
`--tailscale-auth-key KEY` / `--tailscale-auth-key=KEY` is accepted for
compatibility, but the direct value is visible in host process arguments and
can enter shell history; prefer stdin. Never paste a real key into a log,
ticket, guide, test fixture, or repository file.

The host validates the key before marker/template/VM side effects. It streams
the value to a root-only guest helper, which stores it briefly as a mode-0600
file under `/run`, calls Tailscale with `--auth-key=file:<path>`, then
zero-overwrites and removes it. The key is not placed in the guest SSH command,
normal output, global proxy marker, or image. Invalid/revoked keys fail loudly;
create-vm does not claim authenticated success. If the daemon is already
`Running`, a later create-vm discards the newly supplied key without a
second `tailscale up`.

NIN-270 and NIN-271 share one directional, destination-based firewall. The
root-owned nftables policy accepts conntrack `established,related` replies to
Tailscale peers and rejects fresh output to `100.64.0.0/10` and
`fd7a:115c:a1e0::/48`; documented device-local Quad100 endpoints remain allowed.
It also rejects NEW/untracked non-loopback output to IPv4
`10/8`, `172.16/12`, `192.168/16`, `127/8`, `169.254/16`, and `198.18/15`,
plus IPv6 `fc00::/7` and `fe80::/10`. This covers direct NAT paths and
Tailscale subnet routes. Guest traffic on `lo` remains allowed for local
services and the NIN-273 proxy listener. The only private-address
infrastructure exceptions are TCP/UDP DNS to Lima's `192.168.5.2` gateway and
IPv6 neighbor-discovery/MLD control packets. Public destinations remain allowed, so this is
not a proxy-only or public-port-exposure policy.

The existing `nine-lima-tailscale-inbound-only.service` is active and enabled
even while a no-key VM reports `NeedsLogin`; `lima-cli verify-vm` checks the
sets and effective rules read-only. NIN-272 remains responsible for public-port
exposure controls.

---

## 三、 自動化安全合規驗證 (19 項測試)

喺 Mac 本地建立並執行驗證腳本 `~/lima-shared/verify-security.sh`，實測結果全數通過：

```text
═══ 0. Instance state ═══
  ✅ PASS: instance running (vz / aarch64)

═══ 1. VM cannot WRITE any Mac data ═══
  ✅ PASS: write to ~/lima-shared blocked (Read-only file system)
  ✅ PASS: write to Mac home blocked (path not even visible)
  ✅ PASS: no evil file exists on Mac
  ✅ PASS: no evil file in Mac home

═══ 2. VM cannot READ sensitive Mac files (~/.ssh etc.) ═══
  ✅ PASS: ~/.ssh not visible inside guest
  ✅ PASS: shared folder readable (by design)

═══ 3. VM CAN write inside itself (its own disk) ═══
  ✅ PASS: write+read inside VM works (isolation != broken)

═══ 4. Outbound internet works (fetch from internet) ═══
  ✅ PASS: HTTPS outbound to npm registry works (HTTP 200)
  ✅ PASS: DNS resolution works

═══ 5. Guest cannot reach host's loopback services (hostLoopback=false) ═══
  ✅ PASS: canary listener up on Mac 127.0.0.1
  ✅ PASS: guest blocked from host 127.0.0.1 services

═══ 6. Nothing exposed to LAN/public (binds are 127.0.0.1 only) ═══
  host-side bind address(es): 127.0.0.1:18924
  ✅ PASS: guest service bound to 127.0.0.1 only
  ✅ PASS: LAN IP (10.129.13.155) cannot reach guest service

═══ 7. Toolchain: node / npm / npx ═══
  ✅ PASS: node v24.19.0
  ✅ PASS: npm 11.16.0
  ✅ PASS: npx 11.16.0

═══ 8. SSH access works (local only) ═══
  ✅ PASS: SSH reachable at 127.0.0.1:50151
  ✅ PASS: SSH NOT reachable from LAN IP (connection dropped)

════════════════════════════════
RESULT: 19 passed, 0 failed
════════════════════════════════
```
