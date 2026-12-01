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
lima-cli start-vm           # 直連啟動。要走 host proxy：lima-cli start-vm --proxy 8888
lima-cli verify-vm          # 14 項驗證
limactl shell my-app        # 進入 VM
```

### lima-cli 指令

| 指令 | 用途 |
|---|---|
| `lima-cli setup` | 一次性：裝 Lima + 部署 CLI/模板/guides/skills |
| `lima-cli create-vm [name] [flags]` | 建加固 VM（自動 14 項驗證）；name 預設 = 當前資料夾名 |
| `lima-cli start-vm [name] [--proxy PORT]` | 啟動 VM。有 `--proxy` 就只走 host `127.0.0.1:PORT`，冇就直連。唔會自動探測 proxy |
| `start-vm [name] [--proxy PORT]` | 同上，安裝喺 `~/.local/bin` |
| `lima-cli verify-vm [name]` | 驗證工具鏈 / 出站 / 唯讀掛載 / network posture |
| `lima-cli create-vm --dry-run` | 預覽會建咩 |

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
| `bin/lima-cli` | 統一 CLI entry（setup / create-vm / start-vm / verify-vm） |
| `bin/start-vm` | `lima-cli start-vm` 的短命令 |
| `scripts/build-and-deploy.sh` | 一鍵部署全部組件到使用位置 |
| `scripts/create-vm.sh` / `verify-vm.sh` / `install-lima.sh` | CLI 後端腳本 |
| `templates/hardened.yaml` | 加固模板（vz、NAT、唯讀掛載 + provisioning） |
| `agents/lima-cli/SKILL.md` | Agent skill master copy（教 coding agent 用 lima-cli） |
| `guides/` | 完整指南（部署到 `~/lima-shared/nine-lima/guides/`，VM 內可見） |

詳細說明見 [guides/toc.md](guides/toc.md)。
