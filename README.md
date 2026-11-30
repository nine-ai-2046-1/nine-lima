# nine-lima

Follow [guides/toc.md](guides/toc.md) to start.

## 一鍵開箱（推薦）— lima-cli

部署一次，之後喺**任何 folder** 直接用（VM 名預設 = 當前資料夾名）：

```bash
# Clone repo
git clone https://github.com/nine-ai-2046-1/nine-lima.git && cd nine-lima

# 一次性：裝 Lima（免 Admin + SHA256）+ 部署 CLI / 模板 / guides / skills
./bin/lima-cli setup

# 之後喺任何 project 目錄：
cd ~/projects/my-app
lima-cli create-vm          # 建加固 VM「my-app」（opencode/python/node/edge-tts 齊晒）
lima-cli verify-vm          # 14 項驗證
limactl shell my-app        # 進入 VM
```

### lima-cli 指令

| 指令 | 用途 |
|---|---|
| `lima-cli setup` | 一次性：裝 Lima + 部署 CLI/模板/guides/skills |
| `lima-cli create-vm [name] [flags]` | 建加固 VM（自動驗證）；name 預設 = 當前資料夾名 |
| `lima-cli verify-vm [name]` | 驗證工具鏈 / 出站 / 唯讀掛載 / network posture |
| `lima-cli create-vm --dry-run` | 預覽會建咩 |
| `lima-cli create-vm-ct [name] [flags]` | 建 hardened-ct：guest 內 Cloudflare Tunnel + opencode service |
| `lima-cli verify-vm-ct [name]` | 驗證 127.0.0.1、remote=false、隔離、公開 URL 冇 Bypass |
| `lima-cli create-vm-ct --help` | ct 全套 flags |

### Coding agent 集成

`build-and-deploy.sh` 會將 skill 部署到各 agent，用家可直接打 **`/lima-cli`** 觸發：

| Agent | 位置 |
|---|---|
| OpenCode | `~/.config/opencode/skills/lima-cli/` |
| Cursor | `~/.cursor/skills/lima-cli/` |
| Copilot (VSCode) | `~/Library/Application Support/Code/User/prompts/lima-cli.prompt.md` |
| Claude Code / Codex 等 | `~/.claude/skills/` + `~/.agents/skills/` |

### 部署最新版本

```bash
./scripts/build-and-deploy.sh          # 部署最新 scripts/template/guides/skills
./scripts/build-and-deploy.sh --check  # dry-run：只睇會改咩
```

## 檔案結構

| 檔案 | 用途 |
|---|---|
| `bin/lima-cli` | 統一 CLI entry（setup / create-vm / create-vm-ct / verify-vm / verify-vm-ct） |
| `scripts/build-and-deploy.sh` | 一鍵部署全部組件到使用位置 |
| `scripts/create-vm.sh` / `verify-vm.sh` / `install-lima.sh` | 一般加固 VM 後端 |
| `scripts/create-vm-ct.sh` / `verify-vm-ct.sh` | Cloudflare Tunnel VM 後端 |
| `scripts/qemu-host-isolate.sh` | 只限 Linux/qemu 嘅 host 隔離 helper（macOS 唔使） |
| `templates/hardened.yaml` | 加固模板（vz、NAT、唯讀掛載 + provisioning） |
| `templates/hardened-ct.yaml` | Tunnel 變體：vz、`hostLoopback: false`、禁止 port forward。冇帳號資料 |
| `agents/lima-cli/SKILL.md` | Agent skill master copy（教 coding agent 用 lima-cli） |
| `guides/` | 完整指南（部署到 `~/lima-shared/nine-lima/guides/`，VM 內可見） |

### Cloudflare Tunnel VM（hardened-ct）

另一部電腦：`git clone` 之後 `./bin/lima-cli setup`，然後喺 project 目錄跑 `lima-cli create-vm-ct`。完整步驟、邊啲要你事先喺 Cloudflare 做好、邊啲 CLI 先做，見 [guides/06-cloudflare-tunnel-vm.md](guides/06-cloudflare-tunnel-vm.md)。

下面全部係示意值。真正建立會拒絕 `example.com` 同全 0 id。Token 檔內容唔好寫入 repo。

```bash
lima-cli create-vm-ct my-vm --dry-run --non-interactive \
  --domain example.com \
  --human-hostname opencode-my-vm.example.com \
  --api-hostname opencode-my-vm-api.example.com \
  --account-id 00000000000000000000000000000000 \
  --zone-id 00000000000000000000000000000000 \
  --tunnel-name opencode-my-vm \
  --tunnel-id 00000000-0000-4000-8000-000000000000 \
  --tunnel-token-file /path/to/tunnel.token \
  --access-email operator@example.com \
  --access-idp one-time-pin+independent-mfa \
  --access-client-id 00000000000000000000000000000000.access \
  --access-client-secret-file /path/to/access.secret
```

macOS 用 `vz` + `hostLoopback: false`。Linux/qemu 要同時加 `--allow-qemu --apply-qemu-isolation`，否則 CLI 拒絕啟動。

詳細說明見 [guides/toc.md](guides/toc.md)。
