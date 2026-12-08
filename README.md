# nine-lima

Follow [guides/toc.md](guides/toc.md) to start.

## 一鍵安裝（macOS 免 Admin）

```bash
/bin/bash -c "$(curl -fsSL https://raw.githubusercontent.com/nine-ai-2046-1/nine-lima/main/install.sh)"
```

> 若 GitHub repo 設為 Private，已登入 `gh` 嘅用家可直接跑：`gh api repos/nine-ai-2046-1/nine-lima/contents/install.sh -H "Accept: application/vnd.github.raw" | /bin/bash`（或先 `git clone` 再跑 `./install.sh`）。

## 快速開始 — `lima-cli`

安裝一次之後，喺**任何 folder** 直接用（VM 名預設 = 當前資料夾名）：

```bash
# 如首次安裝後 ~/.local/bin 未加入 PATH：
echo 'export PATH="$HOME/.local/bin:$PATH"' >> ~/.zshrc && source ~/.zshrc

# 喺任何 project 目錄建立加固 VM：
cd ~/projects/my-app
printf '%s' "$OPENCODE_PASSWORD" | lima-cli create-vm --opencode-username opencode-user --opencode-password-stdin --opencode-port 4400
# Optional: add --proxy PORT explicitly for marker-driven outbound (no auto-detect).

lima-cli verify-vm                       # 驗證 runtime 無 sudo/root + 工具鏈 + 網絡 + 唯讀掛載
lima-cli verify-vm --compromise-test     # 執行假設失陷（assumed-compromise）隔離測試
lima-cli tailscale login                 # （可選）由 Mac host 觸發瀏覽器 AuthURL 登入 Tailscale
limactl shell my-app                     # 進入 VM
```

> **注意（Tailscale 權限邊界）**：由於 finalized VM 已永久撤銷 runtime `sudo` 且刻意唔開放 `tailscale set --operator`（防止 guest 代理或失陷程序自行開啟 `funnel`/`serve`/`--ssh` 或 `logout`），喺 VM 入面直接跑 `tailscale up` 會被拒絕。請一律喺 **Mac host** 透過 `lima-cli tailscale login|auth-key|status` 管理 Tailscale。

### `lima-cli` 指令

| 指令 | 用途 |
|---|---|
| `lima-cli setup` | 一次性：裝 Lima 2.3.0（免 Admin + SHA256 校驗）+ 部署 CLI / 模板 / guides / skills |
| `lima-cli create-vm [name] [flags]` | 建立並 finalize 加固 VM（自動執行完整驗證）；`name` 預設 = 當前資料夾名 |
| `lima-cli create-vm [name] --dry-run` | 預覽將會建立嘅 VM 配置，唔作任何變更 |
| `lima-cli start-vm [name] [--proxy PORT]` | 啟動已存在 VM（自動同步模板策略、收斂 proxy/direct 及驗證；支援 `--tailscale-auth-key-stdin\|-file`） |
| `lima-cli tailscale login [name] [--proxy PORT] [--no-wait]` | 在已 finalize VM 上啟動一次性互動登入，喺 Mac 印出 `https://login.tailscale.com/...` AuthURL |
| `lima-cli tailscale auth-key [name] (--stdin \| --file PATH) [--proxy PORT]` | 透過一次性 256-bit token handoff 安全為已 finalize VM 注入 Tailscale auth key（零磁碟/argv 殘留） |
| `lima-cli tailscale status [name]` | 免特權檢視 VM 內 `tailscale status` 及 `tailscale ip -4` |
| `lima-cli verify-vm [name]` | 完整驗證：runtime 撤權、freshness、工具鏈、出站、唯讀掛載、網絡隔離、模板漂移 |
| `lima-cli verify-vm [name] --freshness-only` | 只跑當下簽名 APT / unattended-upgrades / npm `opencode` 最新版本檢查 |
| `lima-cli verify-vm [name] --compromise-test` | 以無特權 guest 身份執行失陷模擬測試，驗證無提權、Tailscale daemon 鎖定及 host/LAN 隔離 |
| `lima-cli check-drift [name]` | 唯讀三方漂移檢查（repo 模板 vs `~/.lima/_templates/hardened.yaml` vs instance `lima.yaml`） |
| `lima-cli proxy <status\|ensure\|stop\|sync-env> [name]` | 管理及檢查窄路 `ssh -R` + SSRF relay 代理通道 |

### Coding agent 集成

`build-and-deploy.sh`（由 `install.sh` / `lima-cli setup` 自動呼叫）會將 skill 部署到各 agent，用家可直接打 **`/lima-cli`** 觸發：

| Agent | 位置 |
|---|---|
| OpenCode | `~/.config/opencode/skills/lima-cli/` + `~/.config/opencode/command/lima-cli.md` |
| Cursor | `~/.cursor/skills/lima-cli/` |
| Copilot (VSCode) | `~/Library/Application Support/Code/User/prompts/lima-cli.prompt.md` |
| Claude Code / Codex 等 | `~/.claude/skills/lima-cli/` + `~/.agents/skills/lima-cli/` |

### 本地開發重新部署

```bash
./scripts/build-and-deploy.sh          # 部署最新 scripts/template/guides/skills
./scripts/build-and-deploy.sh --check  # dry-run：只睇會改咩
```

## 檔案結構

| 檔案 | 用途 |
|---|---|
| `install.sh` | 一鍵安裝腳本（自動 clone/更新源碼至 `~/.local/share/nine-lima-src` 並執行 `lima-cli setup`） |
| `bin/lima-cli` | 統一 CLI 入口（`setup` / `create-vm` / `start-vm` / `tailscale` / `verify-vm` / `check-drift` / `proxy`） |
| `scripts/build-and-deploy.sh` | 部署 CLI、加固模板、guides 及各 agent skills 到本機使用位置 |
| `scripts/install-lima.sh` | 免 Admin 安裝 Lima 2.3.0 至 `~/.local`（含官方 SHA256 校驗） |
| `scripts/create-vm.sh` / `scripts/start-vm.sh` | VM 建立與啟動生命週期管理（含 proxy marker 收斂、256-bit token Tailscale handoff 與 runtime finalization） |
| `scripts/tailscale-vm.sh` / `scripts/tailscale-handoff-lib.sh` | Host 端受控 Tailscale 登入（互動 AuthURL / one-shot auth-key handoff / status），無需開放 guest `--operator` 或 `sudo` |
| `scripts/verify-vm.sh` / `scripts/run-compromise-test.sh` / `scripts/compromise-guest.sh` | 完整安全邊界驗證、freshness 檢查及失陷隔離測試 |
| `scripts/check-template-drift.sh` | 唯讀模板與實例漂移檢測 |
| `scripts/proxy.sh` / `scripts/proxy-relay.py` | 窄路代理隧道管理與 host 端 SSRF 過濾 relay |
| `templates/hardened.yaml` | 加固 Lima 模板（`vz`、全端口自動轉發停用、唯讀掛載、nftables 隔離、build-time 撤權） |
| `agents/lima-cli/` | Agent skill 與 OpenCode command master copy |
| `guides/` | 完整使用與解鎖指南（部署到 `~/lima-shared/nine-lima/guides/`，VM 內唯讀可見） |

詳細說明見 [guides/toc.md](guides/toc.md)。
