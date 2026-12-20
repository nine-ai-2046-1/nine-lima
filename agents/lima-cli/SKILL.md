---
name: lima-cli
description: Use when the user wants to create, set up, start, stop, shell, list, verify or troubleshoot a hardened Lima VM — triggers like "create a VM", "hardened lima", "lima vm", "start a vm for opencode/python/node", "stop the vm", "verify the vm", "開 VM", "建 VM", "開箱 VM", "lima-cli". One-shot bootstrap wrapping: lima-cli setup | create-vm | start-vm | verify-vm, plus thin limactl start|stop|shell|list. lima-cli start is not start-vm.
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
| `lima-cli create-vm [name] [flags]` | 建加固 VM（建完自動跑 full verify；check 數見下） |
| `lima-cli start-vm [name] [--proxy PORT]` | Start an existing VM (NIN-291): wraps `limactl start` + marker → ensure → guest converge → sync-env; `--proxy` = host-proxy port (1-65535, no default, no auto-detect), omit = direct network |
| `lima-cli start [args...]` | Thin `limactl start` only. **Not** `start-vm`: does not run `start-vm.sh` or marker → ensure → converge → sync-env. No folder-name default |
| `lima-cli stop` / `shell` / `list [args...]` | Thin `limactl` front door (NIN-393). Same verb, remaining args unchanged. No folder-name default |
| `lima-cli restart [args...]` | Thin `limactl restart` |
| `lima-cli delete` / `remove` / `rm INSTANCE` | Thin `limactl delete`. An explicit instance name is required. No folder-name default, no automatic `-y` / `--tty=false` |
| `lima-cli verify-vm [name]` | Full verification, including runtime privilege lockdown, point-in-time APT/npm freshness, toolchain, outbound, read-only mounts and network posture |
| `lima-cli verify-vm [name] --freshness-only` | Read-only NIN-269 freshness check: APT/holds/security candidates/timers/dry run, reboot state, and OpenCode npm `latest` |
| `lima-cli verify-vm [name] --compromise-test` | NIN-267 unprivileged assumed-compromise containment suite (proves no escalation + host/LAN isolation) |
| `lima-cli check-drift [name]` | NIN-280: read-only three-way template drift check (repo template vs deployed `~/.lima/_templates/hardened.yaml` vs instance `lima.yaml`); no name = host-wide, a name = that VM only; exit 0 clean / 1 drift / 2 usage error; never writes, never probes a port |
| `lima-cli create-vm --dry-run` | 預覽會建咩（唔真係建） |

- **create-vm / start-vm / verify-vm / proxy 嘅 VM 名預設 = 當前資料夾名**（lowercase + sanitize）。例：喺 `~/projects/my-app` 打 `lima-cli create-vm` → VM 名 `my-app`
- **start / stop / shell / list / restart / delete / remove / rm 唔用資料夾名做預設**，原樣轉去 `limactl`
- 官方 `lima`（`~/.local/bin/lima`）唔會被 setup 覆蓋。`lima stop` 仍然唔會停 VM；要用 `lima-cli stop <名>`
- create-vm flags：`--cpus N`、`--memory SIZE`、`--disk SIZE`、`--skip opencode`、
  `--profile minimal|standard|full`（NIN-780：預設 standard = 現行 toolchain；
  minimal 省 rust/gh/nine-gh/linear/agy；full 目前同 standard 裝同一套）、
  `--timing-json [PATH|-]`（NIN-780：每 stage host timing JSON；唔俾 PATH 寫
  `./create-vm-timing-<vm>-<epoch>.json`，`-` 印去 stdout）
- verify check 數：`scripts/verify-vm.sh` 靜態有 158 個 `ok`/`bad`/`check_cmd`
  call site（`grep -cE '^[[:space:]]*(ok|bad|check_cmd)[[:space:]]' scripts/verify-vm.sh`，
  2026-12-20 NIN-780 數）；實際跑幾多項視 profile / `--skip opencode` /
  OpenCode configured / proxy marker 分支而定，以輸出尾 `RESULT: N passed` 為準，
  唔好引用固定項數。`--pre-finalize` 只跑 finalizer 相關子集，full verify
  喺 finalizer 之後跑一次

## 標準工作流

1. 唔確定裝好未 / 新機器 → `lima-cli setup`
2. 由用家 project 目錄跑 `lima-cli create-vm [名]`（需時未實測，以 `--timing-json` 實測為準；量測協議見 `scripts/measure-create-vm.sh`：主表三條 ephemeral baseline（A full create／B clone+`--fast-start`／C clone+full converge，落指令 → health ok=true；clone S3、`--fast-start` NIN-781、health NIN-783 未落地時明寫 unavailable 唔填數字），cold/warm 分佈同兩個 boot baseline 保留做輔助診斷，另有 boot 診斷時間線段）
3. 完成會自動跑 verify — **全 PASS 先好告知用家成功**；有 FAIL 就按輸出排查
4. 之後每次啟動已存在 VM → `lima-cli start-vm [名] [--proxy <port>]`（NIN-291，九 lima 政策啟動）。`lima-cli start <名>` 只係薄轉 `limactl start`，唔跑 marker → ensure → converge → sync-env
5. 之後用家入 VM：`lima-cli shell <名>`（薄轉 `limactl shell`）

## 安全原則（nine-lima 指南）

- 預設全封鎖：`vmType: vz`、純 NAT 出站、唯讀 `~/lima-shared` 掛載、SSH 加固、containerd 全關
- 現行模板 `hostLoopback: false` + Clash 窄路 proxy（guest → ssh -R 隧道 → 過濾 relay → host Clash，NIN-273）；guest 碰唔到 host loopback、LAN 全封（指南 05）
- Guest 出站：`create-vm --proxy <port>` / `start-vm --proxy <port>`（1-65535，冇預設值、唔 auto-detect）
  → marker=present 全部經窄路 proxy；唔傳 flag → absent 直連；狀態用
  `lima-cli proxy status` 睇、壞咗用 `lima-cli proxy ensure` 修
- **唔好擅自**加 writable mount、開 port forward、改 network 設定；有需要按指南 05「逐樣解鎖」

## Troubleshooting

- VM 狀態：`lima-cli list`；停止：`lima-cli stop <名>`；進入：`lima-cli shell <名>`；刪除：`lima-cli remove <名>`（必須寫名）。政策啟動：`lima-cli start-vm <名> [--proxy <port>]`。`lima-cli start` ≠ `start-vm`。官方 `lima stop` 唔會停 VM
- Guest 內：`cloud-init status`、`sudo tail -50 /var/log/cloud-init-output.log`
- 指南全套：`~/lima-shared/nine-lima/guides/`（Mac 同 VM 入面都見到，唯讀），由 `toc.md` 開始

## Fast vs full start（NIN-781）

- 默認（唔加 flag）／`--converge`：每次 boot 全收斂 — template 改咗、toolchain 要更新、新 base VM 晉升前、或者唔肯定狀態時用呢個；新 base 晉升前必須 full verify。
- `--fast-start`（只限 `start-vm`，opt-in）：已知 template/epoch/toolchain 冇變、上一輪 health `ok=true`、想快啲入返同一部 VM 先用。四項證據（template sha256、provision epoch、lockfile/`npm ls -g` hash、上一輪 health ok）缺一自動 fallback 全收斂並講明原因，唔會 silent skip；skip 後 health 唔過會自動 full converge 一次。`create-vm --fast-start` 係 usage error。
- `lima-cli list --health`：顯示每部 VM 嘅 `health_ok` 同 `freshness_age`（health 未落地時明寫 unavailable/unknown）。
