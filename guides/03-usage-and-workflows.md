# 03 - 日常使用手冊與工作流

> 本文件介紹點樣進入 VM、檔案傳遞與隔離邏輯、以及點樣使用預裝好嘅全套開發工具鏈。

---

## 一、 點樣進入 VM

### 1. 互動式進入 Shell（日常開發最常用）
喺 Mac 終端機直接輸入：
```bash
limactl shell oc1
```
你會見到 Prompt 變成：
```bash
lima@lima-hardened:~$
```
- **離開 VM 回到 Mac**：打 `exit` 或者撳鍵盤 `Ctrl + D`。

### 2. 設置快捷別名 (Alias)
為咗唔使每次打長指令，可以喺 Mac 終端執行：
```bash
echo "alias vm='limactl shell oc1'" >> ~/.zshrc
source ~/.zshrc
```
以後喺 Mac Terminal 打一個字 **`vm`** 即可秒速進入！

### 3. 非互動式單次指令執行
如果只係想由 Mac 觸發一次性任務，唔需要入去互動介面：
```bash
limactl shell oc1 -- node -v
limactl shell oc1 -- python3 script.py
limactl shell oc1 -- cargo test
```

---

## 二、 檔案共享與隔離關鍵觀念

### ⚠️ 重要提醒：`~` 到底係邊度？

- **喺 Mac 打 `ls ~`**：係你部 Mac 嘅真實家目錄 `/Users/IMTCRS`。
- **喺 VM 打 `ls ~`**：係 VM 內部虛擬硬碟嘅 `/home/lima.guest`。

**兩者完全無關！**
即使喺 VM 入面執行 `rm -rf ~/*` 或者產生大量垃圾檔案，你 Mac 本身嘅文件、桌面、下載目錄**完全 0 影響**。

---

## 三、 點樣傳檔案入 VM 開工？

因為我哋實施咗「最高安全唯讀策略」，檔案流動建議遵循以下模式：

### 模式 A：透過共享目錄 `~/lima-shared`（推薦）
1. **喺 Mac 端**：將代碼或資源放入 `~/lima-shared`：
   ```bash
   cp -r ~/my-project ~/lima-shared/
   ```
2. **入去 VM 端**：檔案會以**唯讀方式**出現在 `/Users/IMTCRS/lima-shared/`。
3. **複製至工作區開工**：
   ```bash
   cp -r /Users/IMTCRS/lima-shared/my-project ~/my-project
   cd ~/my-project
   npm install      # 此時喺 VM 專屬磁碟內寫入，不受限制且不會污染 Mac！
   ```

### 模式 B：使用 `limactl copy` 直接推入（類似 `docker cp`）
由 Mac 終端機直接將檔案傳送到 VM 嘅內部目錄：
```bash
# 複製單一檔案
limactl copy ./server.js hardened:~/

# 遞歸複製資料夾
limactl copy -r ./my-node-app hardened:~/
```

### 模式 C：直接於 VM 內透過 Git 拉取（最乾淨）
VM 擁有完整出站網絡，可直接於內部進行 Git 操作：
```bash
limactl shell oc1
git clone https://github.com/user/repo.git
```

---

## 四、 預裝工具鏈驗證清單

當前 VM `hardened` 已預裝並配置好以下工具（全數加入登入 Shell 之 PATH）：

| 工具 | 執行指令 | 當前已驗證版本 | 安裝來源 |
|---|---|---|---|
| **Node.js** | `node -v` | `v24.19.0` | Ubuntu 官方簽名倉庫 |
| **npm** | `npm -v` | `11.16.0` | 官方倉庫隨附 |
| **npx** | `npx -v` | `11.16.0` | 官方倉庫隨附 |
| **TypeScript** | `tsc --version` | `7.0.2` | npm 官方倉庫（NIN-274 build-time 全局安裝） |
| **Python 3** | `python3 --version` | `3.14.8` | Ubuntu 官方倉庫 |
| **Pip 3** | `pip3 --version` | `26.1.2` | Ubuntu 官方倉庫 |
| **Git** | `git --version` | `2.55.0` | Ubuntu 官方倉庫 |
| **GitHub CLI**| `gh --version` | `2.46.0` | Ubuntu 官方簽名倉庫（NIN-276，universe — 非 GitHub GPG 倉庫） |
| **ngh（gh 包裝器）** | `ngh` | `f8bd042`（nine-gh main） | GitHub clone 至 `/opt/nine-gh`，全局安裝 `/usr/local/bin/ngh`（NIN-276） |
| **Linear CLI** | `linear --version` | `0.1.0` | GitHub clone 至 `/opt/linear-cli` + 由源碼 build（npm ci + tsc），全局 symlink `/usr/local/bin/linear`（NIN-277；未認證 — auth 延後） |
| **Rust 語言** | `rustc --version`| `1.97.1` | Ubuntu 官方簽名倉庫（NIN-274，非 Rustup） |
| **Cargo 工具**| `cargo --version`| `1.97.1` | Ubuntu 官方簽名倉庫（NIN-274，非 Rustup） |
| **Vim 編輯器**| `vim --version` | `9.2` | Ubuntu 官方倉庫 |
| **cron (scheduler)** | `crontab -l` | `3.0pl1-209ubuntu1` | Ubuntu signed repos — installed + `systemctl enable --now` at build time, self-verified (NIN-278) |
| **Tailscale** | `tailscale version` | current stable package | Tailscale official signed apt repo; daemon installed + enabled at build time (NIN-266) |

## 五、 Tailscale auth and verification (NIN-266 / NIN-268)

A VM without an auth key still has Tailscale installed and `tailscaled`
active/enabled; `tailscale status --json` reports an unauthenticated backend
(`NeedsLogin`). The generic `lima-cli verify-vm <name>` command checks
command/service state and reports auth state without requiring a tailnet
account.

Because NIN-268 permanently revokes runtime `sudo` inside finalized VMs and
NIN-272 intentionally keeps `tailscale set --operator` unset (so a compromised
guest/agent cannot enable `tailscale funnel`/`serve`, `--ssh`, `--exit-node`,
or `logout`), running `tailscale up` *inside* the guest fails with
`Access denied`. Always authenticate Tailscale from the **Mac host**:

### Option A: Interactive browser login on an existing finalized VM

```bash
lima-cli tailscale login <name>               # direct mode (or add --proxy 9999)
# Open the printed https://login.tailscale.com/... AuthURL in your browser.
# Pass --no-wait to print the URL and return immediately while the bounded
# 10-minute login session remains active in the background.
lima-cli tailscale status <name>
```

### Option B: Auth key via stdin/file (new OR existing finalized VM)

For a fresh one-time key, keep it out of argv/history by piping it on stdin
(works both at initial `create-vm` time and later on any finalized VM via a
single-use 256-bit token-gated boot handoff):

```bash
read -r -s -p 'Tailscale one-time auth key: ' TS_AUTH_KEY
printf '%s' "$TS_AUTH_KEY" | lima-cli tailscale auth-key <name> --stdin
# (or during initial create: printf '%s' "$TS_AUTH_KEY" | lima-cli create-vm <name> --tailscale-auth-key-stdin)
unset TS_AUTH_KEY
printf '\n'

lima-cli verify-vm <name>
lima-cli tailscale status <name>
limactl shell <name> -- systemctl is-active tailscaled
limactl shell <name> -- systemctl is-enabled tailscaled
```

Expected after control-plane acceptance: service checks print `active` and
`enabled`, status includes the VM as running, and `tailscale ip -4` prints a
Tailscale CGNAT address in `100.64.0.0/10`. Do not put the real key in a
command argument, output, issue, or repository file. Revoke/delete the key if
it is reusable or if any command exposed it. This human proof is distinct from
agent-side install/fake-key tests; true account-authenticated success remains
unclaimed until a human performs these checks.

### Tailscale inbound-only policy (NIN-270)

The guest uses one nftables OUTPUT table for NIN-270 and NIN-271. NIN-270
allows conntrack `established,related` replies, then rejects other output to
Tailscale peer addresses in `100.64.0.0/10` and `fd7a:115c:a1e0::/48`; the
device-local Quad100 endpoints remain allowed. NIN-271 adds sets for IPv4
`10/8`, `172.16/12`, `192.168/16`, `127/8`, `169.254/16`, and `198.18/15`, plus
IPv6 `fc00::/7` and `fe80::/10`. Fresh NEW/untracked traffic to those sets is
rejected on non-loopback interfaces, by destination rather than by
`tailscale0`, so direct NAT and Tailscale subnet routes are both covered.

Guest `lo` traffic remains allowed, preserving the NIN-273
`127.0.0.1:<proxy-port>` listener and guest-local services. TCP/UDP DNS to
Lima's `192.168.5.2` resolver and IPv6 neighbor-discovery/MLD control are the
narrow infrastructure exceptions. Conntracked replies are not rejected, so an
authorized remote peer can initiate an inbound session;
public internet is unchanged. The table is not an input firewall and does not
claim NIN-272 public-port exposure enforcement.

Auth-independent checks are:

```bash
limactl shell <name> -- sudo systemctl is-active \
  nine-lima-tailscale-inbound-only.service
limactl shell <name> -- sudo systemctl is-enabled \
  nine-lima-tailscale-inbound-only.service
limactl shell <name> -- sudo nft list chain \
  inet nine_lima_tailscale output
limactl shell <name> -- sudo nft list set \
  inet nine_lima_tailscale nin_lan_v4
limactl shell <name> -- sudo nft list set \
  inet nine_lima_tailscale nin_lan_v6
```

For the sole **human real-key inbound/outbound Tailscale peer proof**, use two
machines authenticated to the same tailnet. First record the VM addresses,
start an explicit test service in the VM, and have the other device reach it:

```bash
VM_TS4="$(limactl shell <name> -- tailscale ip -4)"
limactl shell <name> -- sh -lc 'python3 -m http.server 8123 --bind 0.0.0.0'
# In another terminal on the same-account peer:
curl --fail --max-time 5 "http://${VM_TS4}:8123/"
```

On the peer, start a test HTTP service bound only to the peer's Tailscale
address (replace the placeholders with the peer address and a chosen port),
then from the VM prove fresh output fails:

```bash
# Run on the peer:
python3 -m http.server <PEER-PORT> --bind <PEER-TS-IP>

# Run on the Mac through the VM:
limactl shell <name> -- curl --noproxy '*' --max-time 5 \
  "http://<PEER-TS-IP>:<PEER-PORT>/"
```

The first curl must succeed. The second must not succeed; a connection refused
or unreachable result caused by the local reject is expected. Repeat the
negative test with the peer's `fd7a:115c:a1e0::/48` address when IPv6 is
available.

For the NIN-271 **human real-key subnet-route proof**, configure an authenticated
tailnet device to advertise a known private LAN service and first confirm the
route and service from that peer. Then, from the VM, all of these must fail to
connect (replace the private addresses and port with the known service):

```bash
limactl shell <name> -- curl --noproxy '*' --max-time 5 http://<LAN-10-IP>:<PORT>/
limactl shell <name> -- curl --noproxy '*' --max-time 5 http://<LAN-172-IP>:<PORT>/
limactl shell <name> -- curl --noproxy '*' --max-time 5 http://<LAN-192-IP>:<PORT>/
limactl shell <name> -- curl --noproxy '*' --max-time 5 'http://[<LAN-ULA-IP>]:<PORT>/'
```

Also repeat the positive peer-to-VM service test above. That positive control
proves Tailscale transport and ACL admission; the VM-originated LAN failures
then prove the local output policy rather than a disconnected route. Stop all
temporary services afterward. This authenticated route proof remains
human-invoked; no account key or tailnet detail is stored in this repository.

## 六、 Cron scheduling (NIN-278)

The VM ships `cron` as a **template contract**, not image luck: the
system provision installs the `cron` package from the signed Ubuntu
repos and runs `systemctl enable --now cron` followed by a fail-loud
self-verify (`command -v crontab`, `systemctl is-active cron`,
`systemctl is-enabled cron`). `verify-vm.sh` §1 re-checks the same
read-only on every run (`crontab`, `cron-daemon` — 34 → 36 checks).

### Add / inspect / remove jobs — NO sudo required

Job management is **user-level**: as the unprivileged guest user,
plain `crontab` works with zero sudo/root — this is exactly the path OpenCode
will use later when it creates jobs. The job creator itself is out of scope for
NIN-278.

OpenCode runs as a managed systemd user service when it was configured at
create time. Use the secure credential contract (do not put the password in
shell history):

```bash
printf '%s' "$OPENCODE_PASSWORD" | lima-cli create-vm my-app --proxy 9999 \
  --opencode-username opencode-user --opencode-password-stdin \
  --opencode-port 4400
```

The managed backend remains loopback-only. The gateway on port 4400 binds inside
the guest but NIN-272 permits fresh ingress only from the `tailscale0` peer
ranges; there is no Lima forwarding or public Tailscale endpoint.

After Tailscale authentication, the exact human proof is:

```bash
VM_IP="$(limactl shell my-app -- tailscale ip -4 | head -1)"
curl -fsS -u 'opencode-user:<password>' "http://$VM_IP:4400/api/info"
# From a non-tailnet/public host this must time out/refuse:
curl --connect-timeout 5 -u 'opencode-user:<password>' "http://$VM_IP:4400/api/info"
```

The second check is intentionally a human gate because a no-key disposable VM
cannot authenticate as a real tailnet node.

OpenCode can use the same user-level job path shown here:

```bash
crontab -e               # edit your own crontab ($EDITOR)
crontab -l               # list it
crontab -r               # remove it
# one-shot install without an editor:
printf '%s\n' '* * * * * date >> /tmp/my-job.log 2>&1' | crontab -
```

Proven on `nin278-test` (2026-12-02): `crontab -l` empty → sample job
installed as uid 502 with NO sudo → it **actually fired** within one
minute (journal evidence: `CRON[…]: (lima) CMD (date >> …)` plus the
log line) → `crontab -r` → `no crontab for lima`. Provisioning never
creates, edits or removes any user crontab.

### Cron environment and the proxy — the PROVEN nuance

Cron does not run login shells, so `/etc/profile.d/*` is NOT sourced.
But — proven by a fired job on `nin278-test`, correcting an earlier
assumption — Debian/Ubuntu cron opens a **PAM session for every job**
(`/etc/pam.d/cron` contains `session required pam_env.so`), and
`pam_env` reads `/etc/environment`, which is exactly where NIN-273's
marker-driven proxy block lives. Observed on a marker=`present` VM:

- the fired job saw **6 proxy vars** (`http_proxy=…:9999`, `https_proxy`,
  `HTTP_PROXY`, `HTTPS_PROXY`, `no_proxy`, `NO_PROXY`) → outbound HTTP
  from cron goes through the proxy **automatically** (job result:
  `env_inherited=200`).
- with those vars stripped, direct outbound from cron also worked
  (`forced_direct=200`) — egress from cron is **not proxy-enforced**
  (audit F-24, advisory posture), which is why inheriting the env
  matters.
- an explicit `-x http://127.0.0.1:9999` also works from cron
  (`explicit_proxy=200`) — the supported pattern when a job must pin
  the proxy itself (e.g. a crontab env assignment at the top of the
  crontab).
- marker=`absent` → the block is removed from `/etc/environment` by
  converge → jobs go direct. Mechanism-level inference from the same
  PAM path, NOT re-tested in the NIN-278 cycle (absent-path tests were
  out of scope for it).
- Nothing here auto-detects: the port comes ONLY from the `--proxy`
  marker (D-005); the template injects nothing into cron.
