---
name: lima-cli
description: Use when the user wants to create, set up, start, stop, shell, list, verify, authenticate Tailscale, or troubleshoot a hardened Lima VM — triggers like "create a VM", "hardened lima", "lima vm", "start a vm for opencode/python/node", "stop the vm", "verify the vm", "tailscale login", "開 VM", "建 VM", "開箱 VM", "lima-cli". One-shot bootstrap wrapping: lima-cli setup | create-vm | start-vm | tailscale | verify-vm, plus thin limactl start|stop|shell|list. lima-cli start is not start-vm.
---

# lima-cli — 加固 Lima VM 一鍵開箱

## 幾時用

- 用家話要開 / 建 / 建立 VM、hardened lima、要一部俾 opencode / Python / Node 用嘅沙盒 VM
- 要檢查現有 VM 狀態、工具鏈、網絡或安全邊界
- 新機器第一次用（未裝 Lima、template 或 skills）→ 叫用家跑 `lima-cli setup`

## 指令

**全部喺用家當時所在目錄執行 — 唔好 cd 入 CLI 安裝目錄（~/.local）。**

| 指令 | 用途 |
|---|---|
| `lima-cli setup` | 一次性：裝 Lima（免 Admin + SHA256 校驗）+ 部署 CLI / 模板 / guides / skills |
| `lima-cli create-vm [name] [flags]` | 建加固 VM（建完自動跑 14 項驗證） |
| `lima-cli start-vm [name] [--proxy PORT]` | Start an existing VM (NIN-291): wraps `limactl start` + marker → ensure → guest converge → sync-env; `--proxy` = host-proxy port (1-65535, no default, no auto-detect), omit = direct network; also accepts `--tailscale-auth-key-stdin` / `--tailscale-auth-key-file PATH` |
| `lima-cli tailscale login [name] [--proxy PORT] [--no-wait]` | Host-controlled interactive Tailscale login for an existing finalized VM: reboots cleanly with a bounded 10m root login session, prints the `https://login.tailscale.com/...` AuthURL on the Mac host, and waits for `Running` (unless `--no-wait`) |
| `lima-cli tailscale auth-key [name] (--stdin \| --file PATH) [--proxy PORT]` | Host-controlled Tailscale auth-key login for an existing finalized VM via a single-use 256-bit token handoff during root boot (never writes key to disk/argv/lima.yaml/logs) |
| `lima-cli tailscale status [name]` | Unprivileged `tailscale status` and `tailscale ip -4` inside a running VM |
| `lima-cli start [args...]` | Thin `limactl start` only. **Not** `start-vm`: does not run `start-vm.sh` or marker → ensure → converge → sync-env. No folder-name default |
| `lima-cli stop` / `shell` / `list [args...]` | Thin `limactl` front door (NIN-393). Same verb, remaining args unchanged. No folder-name default |
| `lima-cli restart [args...]` | Thin `limactl restart` |
| `lima-cli delete` / `remove` / `rm INSTANCE` | Thin `limactl delete`. An explicit instance name is required. No folder-name default, no automatic `-y` / `--tty=false` |
| `lima-cli verify-vm [name]` | Full verification, including runtime privilege lockdown, point-in-time APT/npm freshness, toolchain, outbound, read-only mounts and network posture |
| `lima-cli verify-vm [name] --freshness-only` | Read-only NIN-269 freshness check: APT/holds/security candidates/timers/dry run, reboot state, and OpenCode npm `latest` |
| `lima-cli verify-vm [name] --compromise-test` | NIN-267 unprivileged assumed-compromise containment suite (proves no escalation + host/LAN isolation) |
| `lima-cli check-drift [name]` | NIN-280: read-only three-way template drift check (repo template vs deployed `~/.lima/_templates/hardened.yaml` vs instance `lima.yaml`); no name = host-wide, a name = that VM only; exit 0 clean / 1 drift / 2 usage error; never writes, never probes a port |
| `lima-cli create-vm --dry-run` | 預覽會建咩（唔真係建） |

- **create-vm / start-vm / tailscale / verify-vm / proxy 嘅 VM 名預設 = 當前資料夾名**（lowercase + sanitize）。例：喺 `~/projects/my-app` 打 `lima-cli create-vm` → VM 名 `my-app`
- **start / stop / shell / list / restart / delete / remove / rm 唔用資料夾名做預設**，原樣轉去 `limactl`
- 官方 `lima`（`~/.local/bin/lima`）唔會被 setup 覆蓋。`lima stop` 仍然唔會停 VM；要用 `lima-cli stop <名>`
- create-vm flags：`--cpus N`、`--memory SIZE`、`--disk SIZE`

## 標準工作流

1. 唔確定裝好未 / 新機器 → `lima-cli setup`
2. 由用家 project 目錄跑 `lima-cli create-vm [名]`（首次約 7 分鐘）
3. 完成會自動跑 verify — **全 PASS 先好告知用家成功**；有 FAIL 就按輸出排查
4. 之後每次啟動已存在 VM → `lima-cli start-vm [名] [--proxy <port>]`（NIN-291，九 lima 政策啟動）。`lima-cli start <名>` 只係薄轉 `limactl start`，唔跑 marker → ensure → converge → sync-env
5. 之後用家入 VM：`lima-cli shell <名>`（薄轉 `limactl shell`）

## 安全原則（nine-lima 指南）

- 預設全封鎖：`vmType: vz`、純 NAT 出站、唯讀 `~/lima-shared` 掛載、SSH 加固、containerd 全關
- 現行模板 `hostLoopback: false` + Clash 窄路 proxy（guest → ssh -R 隧道 → 過濾 relay → host Clash，NIN-273）；guest 碰唔到 host loopback、LAN 全封（指南 05）
- Guest 出站：`create-vm --proxy <port>` / `start-vm --proxy <port>`（1-65535，冇預設值、唔 auto-detect）
  → marker=present 全部經窄路 proxy；唔傳 flag → absent 直連；狀態用
  `lima-cli proxy status` 睇、壞咗用 `lima-cli proxy ensure` 修
- **Tailscale 權限邊界（Coding Agent 必讀）**：喺 finalized VM 入面，runtime `sudo` 已被永久移除，而且 `tailscale set --operator` 刻意**唔開放**（NIN-268/272），所以喺 VM 入面跑 `tailscale up` 一定會報 `Access denied` / 需要 root。若用家想登入或綁定 Tailscale，**必須喺 Mac host** 跑 `lima-cli tailscale login [name]`（瀏覽器 AuthURL）或 `lima-cli tailscale auth-key [name] --stdin|--file PATH`（一次性 256-bit token handoff），用 `lima-cli tailscale status [name]` 查看狀態。
- **唔好擅自**加 writable mount、開 port forward、改 network 設定；有需要按指南 05「逐樣解鎖」

## Troubleshooting

- VM 狀態：`lima-cli list`；停止：`lima-cli stop <名>`；進入：`lima-cli shell <名>`；刪除：`lima-cli remove <名>`（必須寫名）。政策啟動：`lima-cli start-vm <名> [--proxy <port>]`。`lima-cli start` ≠ `start-vm`。官方 `lima stop` 唔會停 VM
- Tailscale 狀態/登入（由 Mac host 執行）：`lima-cli tailscale status <名>`、`lima-cli tailscale login <名>`
- Guest 內（注意 finalized VM 無 `sudo`）：`cloud-init status`、`tailscale status`
- 指南全套：`~/lima-shared/nine-lima/guides/`（Mac 同 VM 入面都見到，唯讀），由 `toc.md` 開始
