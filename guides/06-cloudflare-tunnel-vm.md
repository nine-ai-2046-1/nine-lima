# 06 - hardened-ct：guest 內 Cloudflare Tunnel

> 用 `lima-cli create-vm-ct` 建立一部 **hardened-ct** VM。
> OpenCode 只用 `opencode service`，只聽 guest `127.0.0.1`，`remote=false`。
> `cloudflared` 跑喺 guest。公網入口係 Cloudflare Tunnel + Access，再加 service password。
> 兩層缺一不可。冇 Bypass。catch-all 係 HTTP 404。
>
> 帳號、zone、tunnel、hostname、email、token、password **全部喺建立嗰陣用 flag 或 prompt 提供**。
> 模板同 git 入面只有示意值。

一般加固 VM 仍然用 `lima-cli create-vm` / `templates/hardened.yaml`（macOS `vz`，`hostLoopback: true`）。呢一章唔改變嗰條路。

## 1. 安全模型

```
瀏覽器
  -> https://<human-hostname>          Access: Allow + email + MFA + Independent MFA
  -> named tunnel（cloudflared 喺 guest）
  -> http://127.0.0.1:<port>           opencode service，Basic Auth

API / 自動化
  -> https://<api-hostname>            Access: 只有 Service Auth + 呢部 VM 嘅 Service Token
  -> 同一條 tunnel、同一個 127.0.0.1:<port>
  -> Basic Auth（username `opencode` + 呢部 VM 專用密碼）

其他 hostname -> HTTP 404
```

- 一部 VM = 一條 named tunnel = 一個 service password = 一粒 Service Token。
- 唔好用 quick tunnel（冇穩定 hostname、冇 Access）。
- 唔好 `opencode serve` / `web` / `--standalone` / `pair --remote` / `hostname 0.0.0.0`。
- 唔好把 service port forward 去 host。Lima 預設會轉發 guest `127.0.0.1`；模板用 `ignore` + `guestIPMustBeZero: false` 先至真係關掉（SSH 仍然經 `ssh.localPort`）。
- 掛載只得 `~/lima-shared`，唯讀。唔好加 `~`、`~/.ssh`、`~/.config`、`~/.aws`、`~/.gnupg`。
- Service password 由 CLI 喺你部機產生（或你畀一個 32 字元以上嘅檔）。唔會印出嚟。
- `opencode service` 唔會開機自動起。`cloudflared` 嘅 systemd unit 會。

Zero Trust **Free** 已包括呢度用到嘅 named tunnel、Access policy、One-time PIN、Service Token。唔使為咗呢份指南買付費計劃。如果控制台冇 Independent MFA，停低，唔好改成 Bypass。

## 2. 你要事先喺 Cloudflare 做好

CLI **唔會**改你嘅 Cloudflare 帳號。建立 VM 之前：

1. Zone 已經喺你個 account 度（你自己嘅 domain）。
2. 一條 **named tunnel**，用 remotely-managed / dashboard config（之後複製 tunnel token，只顯示一次）。
3. 兩個 public hostname，都指向 `http://127.0.0.1:4096`（或者你之後 `--service-port` 用嘅同一個端口）：
   - human，例如 `opencode-<vm>.<your-domain>`
   - api，例如 `opencode-<vm>-api.<your-domain>`
4. Catch-all：**HTTP 404**。唔好再加一條去 service。
5. Human Access application：Action `Allow`，Include 只得你嘅 email，Require MFA，再加上 Independent MFA，session **6 小時**。冇 Bypass。呢個 app 唔好只得 Service Auth。
6. API Access application：Action **Service Auth**，Include 只得呢部 VM 嘅 Service Token，session 6 小時。冇 Allow+IdP，冇 Bypass。
7. DNS 用 tunnel route，唔好手寫 A record 去任何 origin IP。
8. Token、client secret、之後 CLI 產生嘅 service password，放入 password manager。唔好貼上 chat、git、截圖。

`--access-idp` 係你聲明自己用緊嘅 IdP / MFA 標籤（例如 `one-time-pin+independent-mfa`），CLI 會寫入本機 checklist，唔會寄去 Cloudflare。內容如果係 `bypass` / `public` / `none`，CLI 直接拒絕。

## 3. CLI 會做咩

- 安裝 `templates/hardened-ct.yaml` 到 `~/.lima/_templates/hardened-ct.yaml`。
- **macOS**：`vmType: vz`，`networkOpts.hostLoopback: false`，`propagateProxyEnv: false`。
- **Linux**：見第 7 節。冇明確 flag 就拒絕，唔會靜默開一部摸到 host loopback 嘅 VM。
- 裝 guest 工具鏈（同 hardened 一樣嘅 Node / Python / edge-tts）加 **cloudflared**（Cloudflare 簽名 apt）同 **opencode 2.4.2**（`@opencode/cli@2.4.2`）。
- 產生或抄入 service password，跑 `opencode service set`：`hostname 127.0.0.1`、`remote false`、`disabled false`、你嘅 port。
- 確認 guest 本地冇 auth 係 **401**，先至先安裝 tunnel。
- 把 tunnel token 放入 guest `/etc/cloudflared/tunnel.token`（root、mode 600），systemd 用 `--token-file`。唔好用 `cloudflared service install <token>`，因為 token 會出現喺 process list。
- 寫低 `~/.cloudflared/expected-ingress.yml` 俾你對照 dashboard。**cloudflared 唔會讀呢個檔**（ingress 以 Cloudflare-managed config 為準）。
- 跑 `verify-vm` 同 `verify-vm-ct`。

本機秘密只喺：

```text
~/.config/lima-cli/vms/<vm-name>/     目錄 700
  state.env                           冇 token / 密碼
  opencode-service-password           600
  tunnel.token                        600
  access-client-id                    600
  access-client-secret                600
  access-emails.txt                   600
  access-checklist.txt                600
```

## 4. 另一部電腦點跑

```bash
git clone https://github.com/nine-ai-2046-1/nine-lima.git
cd nine-lima
./bin/lima-cli setup
cd ~/projects/my-app
lima-cli create-vm-ct --help
```

`setup` 會把 CLI、兩個模板、guides、skill 裝去 `~/.local`。之後喺任何 project 目錄跑，VM 名預設係資料夾名。

真正建立（換成你自己嘅值；token 用檔，唔好擺上 command line）：

```bash
lima-cli create-vm-ct my-vm --non-interactive \
  --domain your-domain.example \
  --human-hostname opencode-my-vm.your-domain.example \
  --api-hostname opencode-my-vm-api.your-domain.example \
  --account-id <32 hex account id> \
  --zone-id <32 hex zone id> \
  --tunnel-name opencode-my-vm \
  --tunnel-id <tunnel uuid> \
  --tunnel-token-file ~/.config/lima-cli/incoming/tunnel.token \
  --access-email you@your-domain.example \
  --access-idp one-time-pin+independent-mfa \
  --access-client-id <service-token-id>.access \
  --access-client-secret-file ~/.config/lima-cli/incoming/access.secret
```

終端機係 TTY 又冇加 `--non-interactive` 時，缺嘅 flag 會問。Token / secret 嘅 prompt 唔顯示輸入。

只預覽、唔寫檔、唔開 VM：

```bash
lima-cli create-vm-ct my-vm --dry-run --non-interactive ...同上 flags...
```

文件示意值（`example.com`、全 0 account/zone/tunnel id、`operator@example.com`）**dry-run 先至接受**。真正建立會拒絕。

其他 flag：

| flag | 作用 |
|---|---|
| `--service-port` | 預設 4096，範圍 1024–32767。唔好用 49374 |
| `--service-password-file` | 自己提供 32+ 字元單行密碼。唔提供就本機 `openssl rand -base64 32` |
| `--cpus` `--memory` `--disk` | 同 `create-vm` |
| `--skip-tts-skill` | 唔裝 free-tts skill |
| `--reconfigure` | VM 已經係 hardened-ct 時，重寫 service / tunnel。唔存在嘅 VM 唔好加 |
| `--rotate-service-password` | 同 `--reconfigure` 一齊，換新密碼（舊 session 全部失效） |
| `--verify-remote` | 額外用 Service Token + 密碼打 API hostname |
| `--allow-qemu` `--apply-qemu-isolation` | 只限 Linux，而且必須兩個一齊。見第 7 節 |

VM 已經存在又係 hardened-ct：`lima-cli create-vm-ct <name>` 只會啟動同驗證，唔會換 token。唔係 hardened-ct 嘅 VM（例如 `oc1`）CLI 會拒絕，亦唔會停佢。

## 5. 點樣算成功

`verify-vm-ct` 會檢查：

- `hostLoopback: false`（vz）
- port ignore 規則仲喺 `lima.yaml`
- 冇 writable mount、冇 `~/lima-shared` 以外嘅 mount、冇 `hostPort` / `hostIP 0.0.0.0`
- guest `opencode` 係 2.4.2，hostname `127.0.0.1`，port 啱，`remote=false`
- guest `http://127.0.0.1:<port>/api/info` 冇 auth = 401，有 Basic Auth = 200
- listener 唔係 `0.0.0.0`
- cloudflared unit 用 `--token-file`，token 檔 mode 600、owner root，service active
- **冇帶 cookie / Service Token** 打 human URL 同 api URL：302 或 403 先算 Access 喺前面。**200 或 401 算失敗**（401 多數係請求已經打到 origin，Access 冇套用）
- 連唔到（DNS / tunnel 未起）會 WARN，唔當 PASS。go-live 之前再跑一次 `lima-cli verify-vm-ct <name>`

`--verify-remote` 再檢查：有 Service Token 但冇 Basic Auth = 401；兩個都有 = 200。

人用瀏覽器：開 human URL，應該先見到 Cloudflare 登入，而唔係 opencode UI。配對用 guest 入面 `opencode pair`，條 link 一次有效、約 5 分鐘，只可以本機或者 `ssh -L` 開，唔好經公開 URL 轉發。

## 6. 重啟

```bash
limactl start <name>
limactl shell <name> -- nine-lima-ct-up
```

`nine-lima-ct-up` 會 `opencode service start`，並喺 cloudflared unit 唔係 active 時拉起佢。佢唔會印密碼。

qemu VM 每次啟動，`create-vm-ct` 都會再套用 host 隔離（cgroup 唔會跨過 process 重啟）。

## 7. macOS vz 同 Linux qemu

| | macOS | Linux |
|---|---|---|
| 預設 | `vmType: vz`，`hostLoopback: false` | **拒絕建立**，除非你加下面兩個 flag |
| `hostLoopback: false` | Lima 2.3 支援。guest 經 `host.lima.internal` 摸唔到 host loopback | 寫入 yaml 會令 `limactl start` 失敗。預設 true 就係隔離洞 |
| 你要做 | 唔好加 `--allow-qemu` | `--allow-qemu --apply-qemu-isolation` |

`hostLoopback: false` 都唔會擋住「綁喺 host 所有介面、用 host 自己 LAN IP 去連」嘅服務。Host 上嘅服務要綁 `127.0.0.1`。

Linux helper `scripts/qemu-host-isolate.sh` 係實測嗰個洞嘅對應做法，唔係 vz 嘅官方等價物：

- 把該 VM 嘅 `qemu-system` 放進 cgroup `lima-ct-isolate`
- nft 擋呢個 cgroup 主動連去 `127.0.0.0/8`、`172.17.0.0/16`、`172.30.0.0/24`、`::1`、`fe80::/10`
- 例外只得 established/related、DNS 53、以及偵測到嘅 Lima hostagent listen port（而且只限目的地 `127.0.0.0/8`）
- **唔會**改 `/dev/kvm` 嘅權限
- 要 root。`--remove` 只刪 nft table，唔會 `limactl stop`
- 套用完，喺 guest 用一個你自己喺 host `127.0.0.1` 開嘅 canary，確認 `curl host.lima.internal:<port>` 失敗

macOS 用戶唔使跑呢個 helper。

## 8. 唔好做

- 唔好把 token、client secret、service password、`opencode service get env` 輸出寫入 git、聊天、markdown、截圖
- 唔好幾部 VM 共用一條 tunnel 或一粒 Service Token
- 唔好 Access `Bypass`，唔好 API app 用 Allow+IdP，唔好 human app 只得 Service Token
- 唔好 session 長過 6 小時
- 唔好把 ct VM 嘅 `hostLoopback` 改返 `true`，亦唔好加 port forward（指南 05 嗰啲解鎖唔適用）
- 唔好 `chmod` `/dev/kvm` 成 world-accessible
- 唔好把帶有 token 嘅 VM snapshot 放到未加密嘅共享碟

洩漏之後：將該 VM 嘅 Access policy 改成 Block、撤銷佢嘅 Service Token、刪佢條 tunnel，再先處理 VM。細節唔好喺 repo 再抄一份事故手冊；以你自己嘅 Cloudflare 控制台同 password manager 為準。
