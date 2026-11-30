---
name: lima-cli
description: Use when the user wants to create, set up, verify or troubleshoot a hardened Lima VM — triggers like "create a VM", "hardened lima", "lima vm", "start a vm for opencode/python/node", "verify the vm", "開 VM", "建 VM", "開箱 VM", "lima-cli", "create-vm-ct", "Cloudflare Tunnel", "hardened-ct". One-shot bootstrap wrapping lima-cli setup | create-vm | create-vm-ct | verify-vm | verify-vm-ct.
---

# lima-cli — 加固 Lima VM 一鍵開箱

## 幾時用

- 用家話要開 / 建 / 建立 VM、hardened lima、要一部俾 opencode / Python / Node 用嘅沙盒 VM
- 要 Cloudflare Tunnel、遠端 opencode、hardened-ct、`create-vm-ct`
- 要檢查現有 VM 狀態、工具鏈、網絡或安全邊界
- 新機器第一次用（未裝 Lima、template 或 skills）→ 叫用家跑 `lima-cli setup`

## 指令

**全部喺用家當時所在目錄執行 — 唔好 cd 入 CLI 安裝目錄（~/.local）。**

| 指令 | 用途 |
|---|---|
| `lima-cli setup` | 一次性：裝 Lima（免 Admin + SHA256 校驗）+ 部署 CLI / 模板 / guides / skills |
| `lima-cli create-vm [name] [flags]` | 建加固 VM（建完自動跑驗證） |
| `lima-cli verify-vm [name]` | 工具鏈、出站網絡、唯讀掛載、network posture |
| `lima-cli create-vm --dry-run` | 預覽會建咩（唔真係建） |
| `lima-cli create-vm-ct [name] [flags]` | 建 hardened-ct：guest 內 Cloudflare Tunnel + `opencode service` |
| `lima-cli verify-vm-ct [name]` | ct：127.0.0.1、remote=false、port ignore、公開 URL 冇 Bypass |
| `lima-cli create-vm-ct --help` | 完整 flag 列表 |

- **VM 名預設 = 當前資料夾名**（lowercase + sanitize）。例：喺 `~/projects/my-app` 打 `lima-cli create-vm` → VM 名 `my-app`
- create-vm flags：`--cpus N`、`--memory SIZE`、`--disk SIZE`、`--skip-tts-skill`
- create-vm-ct 必要 flags：`--domain` `--human-hostname` `--api-hostname` `--account-id` `--zone-id` `--tunnel-name` `--tunnel-id` `--tunnel-token-file` `--access-email`（可重複）`--access-idp` `--access-client-id` `--access-client-secret-file`
- 可選：`--service-port`（預設 4096）`--service-password-file` `--non-interactive` `--reconfigure` `--verify-remote` `--dry-run`。Linux 先至可以 `--allow-qemu --apply-qemu-isolation`（兩個一齊）

## 標準工作流

1. 唔確定裝好未 / 新機器 → `lima-cli setup`
2. 由用家 project 目錄跑 `lima-cli create-vm [名]`（首次約 7 分鐘）
3. 完成會自動跑 verify — **全 PASS 先好告知用家成功**；有 FAIL 就按輸出排查
4. 之後用家入 VM：`export PATH="$HOME/.local/bin:$PATH" && limactl shell <名>`

## 安全原則（nine-lima 指南）

- 一般 `hardened`：`vmType: vz`、純 NAT 出站、唯讀 `~/lima-shared`、SSH 加固、containerd 全關。`hostLoopback: true` 係呢個模板嘅解鎖狀態（俾 guest 用 host 代理）。要收緊先按指南 05，唔好順手改 ct 模板
- **唔好擅自**加 writable mount、開 port forward、改 network 設定；有需要按指南 05「逐樣解鎖」
- `hardened-ct` 係另一條路，唔好用指南 05 嘅 hostLoopback / port forward 解鎖去改佢

## create-vm-ct（Cloudflare Tunnel）

用家要遠端開 opencode 先用呢條，唔好用 `create-vm` 再人手開 tunnel。

CLI **唔會**代叫 Cloudflare API。用家要事先喺 Cloudflare 做好：named tunnel（remotely-managed，唔係 quick tunnel）、human + api 兩個 public hostname 都指向 `http://127.0.0.1:<port>`、catch-all HTTP 404、human Access = Allow + 指定 email + Require MFA + Independent MFA + session 6h、api Access = 只有 Service Auth + 呢部 VM 專用 Service Token。冇 Bypass。DNS 由 tunnel 指，唔好寫 A record 去 origin。Zero Trust Free 已夠用；控制台冇 Independent MFA 就停，唔好改做 Bypass。

Agent 規則：

- **唔好發明** account id、zone id、tunnel id、hostname、email、token、password，亦唔好把文件入面 `example.com` / 全 0 id 拿去真正建立
- Token / client secret / service password 只用檔案 flag（`--tunnel-token-file`、`--access-client-secret-file`）。唔好叫用家貼落 chat，亦唔好 `cat` 呢啲檔入回覆
- 一部 VM = 一條 tunnel = 一個 password = 一粒 Service Token
- Guest 只跑 `opencode service`：hostname `127.0.0.1`、`remote false`、`disabled false`。唔好 `serve` / `web` / `0.0.0.0` / `pair --remote` / port forward
- `cloudflared` 喺 guest，用 token file，唔好 `cloudflared service install <token>`（token 會出現喺 process list）
- macOS：模板 `vmType: vz` + `hostLoopback: false`。唔好加 `--allow-qemu`
- Linux：`hostLoopback: false` 喺 qemu 會令 `limactl start` 失敗。必須用家明確要 `--allow-qemu --apply-qemu-isolation`。唔好靜默改成冇隔離嘅 VM，亦唔好 `chmod` `/dev/kvm`
- 全 PASS（`verify-vm` 同 `verify-vm-ct`）先算成功。公開 URL 未授權如果係 200 或 401，即係 Access 冇擋喺前面，唔好話成功
- 密碼同 token 喺 `~/.config/lima-cli/vms/<name>/`（700/600）。重啟 guest 之後：`limactl shell <name> -- nine-lima-ct-up`（opencode service 唔會自動開機）

指南：`guides/06-cloudflare-tunnel-vm.md`。

## Troubleshooting

- VM 狀態：`limactl list`；停止/啟動/刪除：`limactl stop|start|delete <名>`
- Guest 內：`cloud-init status`、`sudo tail -50 /var/log/cloud-init-output.log`
- 指南全套：`~/lima-shared/nine-lima/guides/`（Mac 同 VM 入面都見到，唯讀），由 `toc.md` 開始
