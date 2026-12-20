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
| `lima-cli create-vm [name] [flags]` | 建加固 VM（建完自動跑 14 項驗證） |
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
- **唔好擅自**加 writable mount、開 port forward、改 network 設定；有需要按指南 05「逐樣解鎖」

## Troubleshooting

- VM 狀態：`lima-cli list`；停止：`lima-cli stop <名>`；進入：`lima-cli shell <名>`；刪除：`lima-cli remove <名>`（必須寫名）。政策啟動：`lima-cli start-vm <名> [--proxy <port>]`。`lima-cli start` ≠ `start-vm`。官方 `lima stop` 唔會停 VM
- Guest 內：`cloud-init status`、`sudo tail -50 /var/log/cloud-init-output.log`
- 指南全套：`~/lima-shared/nine-lima/guides/`（Mac 同 VM 入面都見到，唯讀），由 `toc.md` 開始

## v2 machine contract（NIN-783 batch 1，agent 用）

- 新唯讀 verb（Rust 編排層）：`lima-cli doctor --json`、`lima-cli schema --json`、`lima-cli list --json [--health]`、`lima-cli status NAME --json [--health]`、`lima-cli logs NAME --json [--stage S] [--lines N]`、`lima-cli health NAME --json`、`lima-cli wait-ready NAME --json [--timeout S] [--interval S]`
- Agent 一律加 `--json`：stdout 係單一 `lima-cli/1` envelope（`schema/ok/command/exit_code/data/error/duration_ms`），唔好 parse 人類文字；契約全文睇 `agents/lima-cli/contract.json` 或 `lima-cli schema --json`（兩者一致，有測試守住）
- Exit code 要引用，唔好一律當失敗重試：`0` OK、`2` USAGE、`3` PRECONDITION、`4` NOT_FOUND、`5` VALIDATION、`7` TIMEOUT、`8` OUTCOME_UNKNOWN、`9` UNSUPPORTED（舊 VM 無 health script）、`11` NO_VIRTUALIZATION_ENTITLEMENT（唔好無限重試，走 Terminal/host runner）、`12` SECURITY_REFUSED、`13` HEALTH_WARN（ok 仍 true）、`14` HEALTH_FAIL
- **health vs verify 分家**：`health` 係 guest 內 2–5 秒唯讀「用唔用得」；`verify-vm` 係 host 側分鐘級安全邊界 gate。**health PASS ≠ 安全驗證通過**；要安全結論必須跑 verify。日常等開機用 `wait-ready`（等 health ok），唔好 sleep 猜
- `list`/`status` 預設唔跑 health（保持快）；要摘要先加 `--health`
- 幾時拒絕：要求加 mount / port forward / 改 network / `--set` 安全欄位 / guest 內 sudo / secret 放 argv（`--tailscale-auth-key` 會被拒，用 `-file`/`-stdin`）——全部拒絕，唔准用 raw `limactl` 繞過 lima-cli
- 未實作 verb（contract 入面 `implemented: false`，例如 exec/start 收窄）唔好扮有得用；batch 2 先落地

## Ephemeral 工位（NIN-782，agent 用）

閉環：`clone-vm base job1 --start` → 用 → `pull` 成果 → `destroy`。**Mac 實機未測**（只 stub/fixture）；真 CoW 秒數、真 clone、真 reauth 轉態唔准聲稱驗證過。

- `lima-cli clone-vm SRC DST [--stop-source --yes] [--start] [--json]`：用新名 restore 成部 instance（Lima CoW）。storage、OpenCode 對話 context、gh/linear token 全部跟住走，**唔做 identity reset、唔清秘密**，clone 完唔使再登入。單次 preflight：SRC 唔存在/DST 已存在/SRC Running（無 `--stop-source`）一律 abort，唔會自動撞名偵測、唔會覆蓋。操作者自己 `list` 揀名
- Tailscale 係唯一跟唔到嘅：`clone-vm SRC DST --reauth --tailscale-auth-key-stdin`（或 `--tailscale-auth-key-file F`，檔案要 0600）只准 clone 首 boot。host 寫 clone-source marker + `nine_clone_reauth` param 開閘，guest root provision 先 `tailscale logout` 清繼承 node（只准 NeedsLogin/Stopped，Running 拒），再經 stdin 入新 key，一次性失效。一般 finalized VM 行 reauth 照舊被拒；唔准重開 funnel/serve。母機冇入過 key 就照 clone，唔使 `--reauth`
- `lima-cli pull NAME GUEST_PATH HOST_PATH [--force] [--json]`：`limactl copy -r` 抽成果出 host（VM 要 Running；host 路徑已存在唔覆蓋，除非 `--force`）
- `lima-cli destroy NAME --pull GUEST=HOST [--pull ...] --confirm-name NAME [--json]`：次序固定 pull 成果 → `tailscale logout`（唔留死 node）→ stop → delete。唔要成果要明文 `--no-pull`；`nine-lima-base` marker 母機拒剷（除非 `--allow-base`）；跳過 logout 要明文 `--keep-tailscale`（可能留死 node）；VM Stopped 又唔 keep-tailscale 會拒（logout 要 Running guest）
- skip-converge（`--fast-start`，NIN-781）未入 main 之前，clone 首 boot 仍可能跑全套 converge；唔好聲稱 clone 開機已經秒級 ready，等 `wait-ready` health ok 先算
