# Lima 安全隔離開發環境指南 (TOC & 入口文檔)

> 本文檔集記錄咗喺 macOS 環境下，**免 Admin 權限**、以**超高安全加固**模式運行 Ubuntu 虛擬機（Lima），提供 Node.js、npm、npx、Python、Rust、Git、GitHub CLI 等工具鏈嘅完整研究、安裝同使用指南。
>
> 語言：廣東話 (Cantonese)
> 目標讀者：開發者、團隊成員、或接手的 AI Agent。

---

## 🤖 給 AI Agent 的操作指令 (Agent Guidance)

如果你係一個接收到呢個專案嘅 AI Agent，請先閱讀以下定位：
1. **本機環境**：macOS (Apple Silicon `arm64`)，當前用戶**冇 admin/root 權限**。
2. **二進制檔案位置**：`~/.local/bin/limactl` 及 `~/.local/bin/lima`（已加入 PATH）。
3. **加固模板**：位於 `~/.lima/_templates/hardened.yaml`。
4. **現有執行中 VM**：名稱為 `oc1` 及 `oc2`，驅動為 Apple 原生 `vz`。
5. **安全原則**：**「預設全封鎖，遇到阻礙先逐樣解鎖」**。任何時候都唔好隨意打開 Mac 全盤寫入權限或綁定 `0.0.0.0` 網絡。

---

## 📚 文檔目錄 (Table of Contents)

### 1. [01-why-lima-and-security.md](./01-why-lima-and-security.md) — 點解揀 Lima？安全性與架構研究
- Docker Desktop vs Podman vs Lima 綜合比較
- 點解 Lima 可以做到「免 Admin 安裝」
- 歷來安全公告與 CVE 漏洞深入審查（包括 vz 驅動防禦分析）
- 固有安全邊界與風險評估

### 2. [02-installation-and-hardening.md](./02-installation-and-hardening.md) — 免 Admin 安裝與超高安全加固實踐
- 官方 Tarball 下載與官方 SHA256SUMS 校驗
- 免 Root 部署到 `~/.local/`
- 超高安全加固配置 `hardened.yaml` 逐行解析
- 19 項自動化安全測試套裝 (`verify-security.sh`)
- Tailscale installation/autostart plus secret-safe `create-vm` auth-key input and proxy-aware daemon configuration (NIN-266)

### 3. [03-usage-and-workflows.md](./03-usage-and-workflows.md) — 日常使用手冊與工作流
- 點樣進入 VM（3 種方法：互動 Shell、單次指令、SSH）
- 檔案共享與隔離原理（Mac ↔ VM 檔案點樣傳）
- 關鍵概念：`~` 是 VM 內部磁碟，絕非 Mac 磁碟！
- 預裝工具鏈驗證（Node v24、npm/npx、Python 3.14、TypeScript、Rust 1.97、gh、ngh、linear、Tailscale、vim）
- Tailscale verification: service state, optional stdin auth, fake-key loud failure, and the deferred human real-key command (NIN-266)
- Cron scheduling (NIN-278): no-sudo user `crontab`, sample job proven to fire, cron env + proxy nuance (PAM `pam_env` reads `/etc/environment`)

### 4. [04-multi-vm-and-lifecycle.md](./04-multi-vm-and-lifecycle.md) — 多 VM 管理與資源配置
- 運行多個不同狀態（State）與獨立儲存（Storage）嘅 VM
- 自訂 RAM、CPU 配置策略
- 動態擴展硬碟（Thin Provisioning）機制
- 用完即棄（Disposable / Ephemeral）沙盒建立與徹底銷毀

### 5. [05-troubleshooting-and-unlocks.md](./05-troubleshooting-and-unlocks.md) — 常見問題與「逐樣解鎖」指南
- 遇到做唔到嘅嘢嗰陣，點樣安全地逐步鬆綁封鎖
- 如何增加可寫輸出目錄
- 如何在 VM 內啟用 Docker/containerd
- 常見指令速查表 (Cheat Sheet)

---

## 📦 一鍵開箱 (One-shot Bootstrap) — 推薦

Agent 或用家只需要提供 **VM 名稱**，一條命令建立「加固配置 + opencode + Python + Node」嘅現成 VM：

```bash
# 1. Clone repo
git clone https://github.com/nine-ai-2046-1/nine-lima.git && cd nine-lima

# 2. （首次）免 Admin 安裝 Lima — 已裝可跳過
./scripts/install-lima.sh

# 3. 一鍵開箱：只需要 VM 名稱
printf '%s' 'a-long-private-password' | ./scripts/create-vm.sh my-app \
  --opencode-username opencode-user --opencode-password-stdin \
  --opencode-port 4400

# 4. 進入 VM 開工
export PATH="$HOME/.local/bin:$PATH"
limactl shell my-app
```

### 開箱檔案結構

| 檔案 | 用途 |
|---|---|
| `templates/hardened.yaml` | 加固模板：vz 驅動、純 NAT 出站、唯讀 `~/lima-shared` 掛載、SSH 加固、containerd 關閉，並附 system/user provisioning 裝齊 Node.js/npm、Python3/pip、opencode |
| `scripts/install-lima.sh` | 免 Admin 安裝 Lima 到 `~/.local`（官方 tarball + SHA256SUMS 校驗，按指南 02） |
| `scripts/create-vm.sh` | 一鍵開箱：安裝模板 → 建立/啟動 VM → 自動跑驗證 |
| `scripts/start-vm.sh` | NIN-291: start an existing VM (wraps `limactl start` + marker → ensure → guest converge → sync-env), optional `--proxy PORT` |
| `scripts/verify-vm.sh` | 驗證工具鏈、出站網絡、唯讀掛載邊界、network posture |
| `scripts/check-template-drift.sh` | NIN-280: read-only three-way template drift check (repo template vs deployed template vs instance `lima.yaml`); exit 1 on drift, never writes |

### create-vm.sh 選項

```text
./scripts/create-vm.sh <vm-name> [選項]
  --cpus N           CPU 數
  --memory SIZE      記憶體（例如 4GiB）
  --disk SIZE        磁碟 GiB（thin provisioning，實際佔用按需）
  --proxy PORT       Use the explicitly selected outbound proxy port
  --opencode-username NAME
  --opencode-password-stdin
  --opencode-port PORT
```

All three OpenCode options are required together. The password is read from
stdin, never an argv value. OpenCode's managed backend remains on guest
loopback; an authenticated gateway uses the supplied username/port and is
reachable only through the existing same-account Tailscale firewall policy.
No Lima forwarding, Serve, Funnel, or OpenTunnel endpoint is created.

開箱完成時會自動跑 `verify-vm.sh`，全部 PASS 先算成功。

---

## 🤖 lima-cli + Coding Agent 集成

部署一次，之後任何 folder 直接用（VM 名預設 = 當前資料夾名）：

```bash
./bin/lima-cli setup        # 一次性：裝 Lima + 部署 CLI/模板/guides/skills
lima-cli create-vm          # 喺 project 目錄：建加固 VM（名 = folder 名）
lima-cli start-vm           # nine-lima start (marker → ensure → converge → sync-env)
lima-cli start|stop|shell|list   # thin limactl; start is NOT start-vm
lima-cli verify-vm          # 14 項驗證
lima-cli check-drift        # NIN-280: detect template drift (repo/deployed/instance), read-only, exit 1 on drift
```

### Agent Skill（`/lima-cli` 觸發）

`agents/lima-cli/SKILL.md` 係 master copy，`build-and-deploy.sh` 會安裝到：

| Agent | 觸發方式 |
|---|---|
| OpenCode | `/lima-cli` slash + 自動 description 觸發 |
| Cursor | `/lima-cli`（`~/.cursor/skills/`） |
| Copilot (VSCode) | `/lima-cli`（User prompt file） |
| Claude Code / Codex | `~/.claude/skills/`、`~/.agents/skills/` 自動偵測 |

### 部署最新版本

```bash
./scripts/build-and-deploy.sh          # 部署最新 scripts/template/guides/skills
./scripts/build-and-deploy.sh --check  # dry-run
```

---

## ⚡ 30 秒極速上手 (Quick Start)

```bash
# 1. 確保 PATH 載入
export PATH="$HOME/.local/bin:$PATH"

# 2. 睇下現有 VM（薄轉 limactl list）
lima-cli list

# 3. 直接入去 Ubuntu 開工（薄轉 limactl shell）
lima-cli shell hardened
# 官方 lima 唔改：lima stop 仍然唔會停 VM。停機用 lima-cli stop <name>。

# 4. 跑安全驗證測試
bash ~/lima-shared/verify-security.sh
```
