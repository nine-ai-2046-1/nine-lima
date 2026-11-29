# nine-lima — 伺服器（Guest VM）設定

主機安裝見 `user-guide.md`。呢份講 **VM 入面**有咩、點嚟、點證明。

## Guest provisioning 步驟

`create-vm.sh` 將 `templates/hardened.yaml` 複製去 `~/.lima/_templates/hardened.yaml`、驗證、
起 VM，然後 Lima 跑兩段 provisioning：

**System mode（root，cloud-init 式）**

1. `apt-get update`
2. 由 Ubuntu 簽名源安裝
   `nodejs npm python3 python3-pip python3-venv git curl ca-certificates unzip`，
   帶 `Acquire::Retries=10`，最多三次。
3. 先試直連。只有喺「有 proxy 變數」**而且**揀咗 loopback 解鎖嘅情況下，先行 host proxy fallback。
4. Fail-fast：`node`、`npm`、`python3` 一定要解析到。

**User mode（登入用戶）**

5. `sudo npm install -g opencode-ai`（三次、`--fetch-retries=5`）。
6. `python3 -m venv ~/.local/share/venvs/free-tts`，再 `pip install edge-tts`。
7. 將 `edge-tts` symlink 入 `~/.local/bin`（Ubuntu login `PATH` 已包含）。
8. 自測：`opencode --version` 同 `edge-tts --version` 要成功，否則 provisioning 失敗，
   錯誤落 serial log。

VM 起之後，主機會由 pinned commit 裝 `free-tts` skill 到
`~/.config/opencode/skills/free-tts/SKILL.md`，並寫 provenance marker
`~/.lima/<vm>/.nine-lima-meta`。

## 工具鏈同預期版本

| 工具 | 指令 | 預期（2026-11） | 來源 |
|---|---|---|---|
| Node.js | `node -v` | v24.x | Ubuntu repo |
| npm | `npm -v` | 11.x | Ubuntu repo |
| npx | `npx -v` | 11.x | Ubuntu repo |
| Python | `python3 --version` | 3.14.x | Ubuntu repo |
| pip | `python3 -m pip --version` | 26.x | Ubuntu repo |
| git | `git --version` | 2.5x | Ubuntu repo |
| opencode | `opencode --version` | 當前 release | npm global |
| edge-tts | `edge-tts --version` | 當前 release | pinned venv |

版本係**觀察**返嚟，唔係承諾：檢查只報實際裝咗咩。major 版本漂移唔一定 FAIL，但一定要報。

## Guest 內檔案佈局

| 路徑 | 類型 | 可寫 | 備註 |
|---|---|---|---|
| `/home/<guest>` | 虛擬磁碟 | 是 | 工作應該只放呢度 |
| `~/.local/bin` | 虛擬磁碟 | 是 | `edge-tts` symlink |
| `~/.local/share/venvs/free-tts` | 虛擬磁碟 | 是 | 隔離 Python venv |
| `~/.config/opencode/skills/free-tts` | 虛擬磁碟 | 是 | agent skill |
| `/Users/<mac-user>/lima-shared` | 主機 virtiofs | **否** | 唯一見到嘅主機路徑 |
| 主機其他路徑 | — | — | 無掛載、見唔到 |

guest 內嘅共享路徑由 Mac 用戶名砌成。腳本用 `ls -d /Users/*/lima-shared` 自己發現，
唔會 hardcode 某個名。

## 網絡 posture 同 SSH

| 屬性 | 值 | 原因 |
|---|---|---|
| Driver | `vz` | Apple Virtualization.framework；無 QEMU 代碼路徑 |
| Networks | `[]` | 無網橋、無 LAN 地址、無入站 |
| 出站 | 用戶模式 NAT | HTTPS/DNS 出得去；入唔到嚟 |
| Host loopback | `false`（預設） | guest 掂唔到 Mac `127.0.0.1` 服務 |
| SSH | 隨機埠、綁 `127.0.0.1` | 只有 Mac 連得到 |
| Agent/X11 轉發 | 關 | key 同 display 唔會漏入 guest |
| 主機 SSH key | 唔載入 | `loadDotSSHPubKeys: false` |

`--allow-host-loopback` 只會反轉 host-loopback 一項。provenance marker 會記 `mode=optin`，
驗證會將嗰行降級做 WARN。

### Host proxy（Clash／Surge 等）

如果 Mac 有 `http_proxy=http://127.0.0.1:7890` 呢類 loopback proxy，Lima 預設會把 host proxy
帶入 guest，並改寫成 `http://192.168.x.x:7890`；但預設 `hostLoopback: false` 之下 guest 掂唔到，
結果 apt／npm／pip 全部 timeout（E2E 實測踩過）。

加固模板已設 `propagateProxyEnv: false`：**host proxy 一律唔入 guest**，guest 直接出網。
`create-vm.sh` 偵測到 loopback proxy 會印 ℹ️ 提示。若 guest 真係要經 proxy，
喺 guest 內部自己設（`/etc/apt/apt.conf.d/`、`npm config set proxy` 等），唔好靠 host 滲透。
`--allow-host-loopback` 模式亦會開返 `propagateProxyEnv: true`，等 guest 經 gateway 用到 host proxy。

## 資源規劃

| 類型 | `--cpus` | `--memory` | `--disk` | 用途 |
|---|---|---|---|---|
| 輕量 | 預設 | 預設 | 預設 | shell、細 script |
| 編譯 | 4 | 8GiB | 60 | 編譯、npm build |
| 批次 | 2 | 4GiB | 40 | 背景工作、多 VM |

磁碟係 thin provisioning：宣告 100 GiB 但用 3 GiB，Mac 上只佔 3 GiB。RAM 唔會 thin——
行緊 4 GiB VM 就真係 reserve 4 GiB。

## 生命週期操作

| 操作 | 指令 | 效果 |
|---|---|---|
| 啟動現有 | `create-vm.sh <vm>` | 啟動、重新驗證、保留磁碟 |
| 冷啟動 | `limactl start <vm>` | 唔會重裝模板 |
| 停止 | `limactl stop <vm>` | 釋放 RAM、保留磁碟 |
| 重建 | `limactl delete <vm>` 再 `create-vm.sh <vm>` | 新磁碟，guest 資料全失 |
| 改 CPU/RAM | delete + 帶 flag 重建 | 唔可以原地改（`limactl edit` 禁止） |
| 檢查 | `limactl list`、`tail -200 ~/.lima/<vm>/serial.log` | 狀態同 provisioning 錯誤 |

## 修補同升級

- `upgradePackages: true` 開機跑 `apt upgrade`。後果：首次開機非確定性、可能更慢；
  為咗減少 patch lag，接受呢個代價。
- 唔 reboot 嘅修補：`limactl shell <vm> -- sudo apt-get update && sudo apt-get upgrade -y`。
- Base image 跟 Lima 更新（`limactl start` 可能刷新 cached image）。
- `opencode-ai` 冇 pin，刷新：
  `limactl shell <vm> -- sudo npm install -g opencode-ai`。
- `edge-tts` 刷新：`~/.local/share/venvs/free-tts/bin/pip install -U edge-tts`。

## 驗證檢查（ID）

`scripts/verify-vm.sh` 每個檢查印一行。ID 穩定，docs 同 tests 都引用同一批。

| ID | 證明咩 |
|---|---|
| `V0-state` | instance 行緊 |
| `V1-live-config` | `~/.lima/<vm>/lima.yaml` 存在 |
| `V2-vz-driver` | `vmType: vz`，唔係 QEMU |
| `V3-no-bridge` | `networks: []`，無網橋 |
| `V4-readonly-mount` | 只有一個 mount、`writable: false` |
| `V5-host-loopback` | false = PASS，true = WARN（有 opt-in 記錄） |
| `V6-ssh-hardening` | agent／X11／keys 轉發全關 |
| `V7-ssh-loopback` | SSH 只聽 127.0.0.1 |
| `V8-containerd-off` | containerd user 同 system 都關 |
| `V9-template-provenance` | 已裝模板由建立至今無變，且同 repo 一致 |
| `S1-vm-disk` | guest 寫到自己虛擬磁碟 |
| `S2-shared-ro` | 寫主機共享被拒 |
| `S3-no-evil-file` | 無檔案漏上 Mac |
| `S4-no-ssh-keys` | guest 見唔到 `~/.ssh` |
| `S5-host-home-hidden` | guest 除咗共享之外見唔到任何主機目錄 |
| `N1-outbound-https` | 出站 HTTPS 返 200 |
| `N2-dns` | DNS 解析正常 |
| `T1-node` | Node.js 解析到並報版本 |
| `T2-npm` | npm 解析到 |
| `T3-npx` | npx 解析到 |
| `T4-python3` | python3 解析到 |
| `T5-pip3` | pip 解析到 |
| `T6-opencode` | opencode 解析到 |
| `T7-edge-tts` | edge-tts 解析到 |
| `T8-git` | git 解析到 |
| `A1-free-tts-skill` | free-tts skill 已裝且被 opencode 偵測到 |

解讀規則：任何 FAIL 都阻止完成。WARN 要原文quote出嚟解釋。SKIP 代表前置條件唔存在
（例如 `--skip-tts-skill`），唔等於 PASS。

## 拆卸同資料銷毀

```bash
limactl stop <vm>
limactl delete <vm>
```

`limactl delete` 會移除 VM 嘅 `diffdisk`、設定、log 同 provenance marker。Lima binary、
已裝模板、`~/lima-shared` 會保留。安全事件之後要查嘅主機殘留：

- `~/.lima/<vm>/` 應該消失
- `~/lima-shared/.verify` 同任何 `evil` artefact 一定唔可以存在
- SSH 埠唔應該再有人聽（`lsof -nP -iTCP -sTCP:LISTEN`）
