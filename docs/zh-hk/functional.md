# nine-lima — 功能說明

## 呢個係咩

nine-lima 將一部普通 macOS 機變成**加固、用完即棄 Ubuntu VM** 嘅供應器，全程免 admin。
佢把四樣平時會走散嘅嘢綁埋一齊：Lima 模板、安裝同驗證腳本、解釋安全邊界嘅文檔、以及
一份唔准 coding agent 自創設定嘅 skill。

成品係一個你可以 `limactl shell` 入去嘅 VM：Node、Python、git、opencode、edge-tts 齊備，
對主機只有一個唯讀窗口，網絡只出不入。

## 能力

| 能力 | 內容 |
|---|---|
| 免 admin 安裝 | Lima tarball 解到 `~/.local`，唔寫 `/Applications`、唔裝特權 helper |
| 一鍵開箱 | `create-vm.sh <name>`：裝模板 → 起 VM → 加 free-tts skill → 驗證 |
| 預設加固 | `vz` driver、無網橋、host loopback 關、單一唯讀掛載、SSH 只綁 127.0.0.1 |
| 預裝工具鏈 | Node/npm/npx、Python 3 + pip + venv、git、curl、unzip、opencode、edge-tts |
| 可證明邊界 | `verify-vm.sh` 逐個檢查 ID 出 PASS/FAIL/WARN；建立時記錄 provenance |
| Agent 合約 | `skills/nine-lima` 強制用腳本、禁止手寫 YAML |
| 雙語文檔 | 四類文檔，英文＋廣東話，結構一致 |
| 多 VM | 獨立名稱、磁碟、SSH 埠、資源分配 |

## 架構

```
macOS 主機（免 admin）
├─ ~/.local/lima-<版本>/           Lima binaries（pinned tarball）
├─ ~/.local/bin/limactl            PATH 上嘅 symlink
├─ ~/.lima/_templates/hardened.yaml  repo 模板嘅已安裝副本
├─ ~/lima-shared/                  guest 唯一見到嘅主機目錄（唯讀）
└─ ~/.lima/<vm>/                   每個 VM 嘅設定、磁碟、serial log、provenance
        │
        └─ VM（Ubuntu、Apple Virtualization.framework、用戶模式 NAT）
             ├─ /home/<guest>      可寫虛擬磁碟
             ├─ /Users/<mac-user>/lima-shared  唯讀 virtiofs 掛載
             └─ 只出站 HTTPS；無入站；無 LAN 路由
```

Repo 係唯一 source of truth：每次 `create-vm.sh` 都會將 `templates/hardened.yaml` 覆蓋落
`~/.lima/_templates/`，覆蓋前備份任何本機改動。用其他方法起嘅 VM 過唔到
`verify-vm.sh`（`V9-template-provenance`）——呢個正正係設計目的。

## 安全模型

| 邊界 | 機制 | 邊個檢查會響 |
|---|---|---|
| 主機檔案系統 | 單一 mount、`writable: false` | `S2-shared-ro`、`S5-host-home-hidden` |
| 主機 loopback 服務 | `hostLoopback: false` | `V5-host-loopback` |
| LAN／入站 | `networks: []`、SSH 綁 127.0.0.1 | `V3-no-bridge`、`V7-ssh-loopback` |
| SSH agent／key | `forwardAgent: false`、`loadDotSSHPubKeys: false` | `V6-ssh-hardening`、`S4-no-ssh-keys` |
| 容器攻擊面 | `containerd.user/system: false` | `V8-containerd-off` |
| Hypervisor CVE 路徑 | `vmType: vz`（無 QEMU） | `V2-vz-driver` |
| 供應鏈 | Lima tarball 按架構 pin；free-tts pin commit + SHA256 | 安裝／建立即中止 |
| 設定被篡改 | provenance marker + 讀 live 設定 | `V9-template-provenance` |

威脅模型假設 **guest 已經被攻陷**。設計目標係：被攻陷嘅 guest 最多只可以破壞自己嘅虛擬磁碟。

## 組件對照

| 路徑 | 責任 |
|---|---|
| `templates/hardened.yaml` | 整個 VM 定義同 provisioning |
| `scripts/install-lima.sh` | 免 admin 裝 Lima，hardcoded digest |
| `scripts/create-vm.sh` | 裝模板、起 VM、裝 skill、記 provenance、驗證 |
| `scripts/verify-vm.sh` | 執行期證據：posture、隔離、網絡、工具鏈 |
| `scripts/install-skill.sh` | 裝 skill 落 opencode／Claude／Cursor |
| `skills/nine-lima/` | Agent 合約：硬規則、流程、解鎖、排錯 |
| `tests/self-verify.sh` | 靜態防線：語法、不變式、文檔 parity、PII、secret |
| `docs/{en,zh-hk}/` | 功能、用家、開發者、伺服器設定四類文檔 |
| `openspec/` | Proposal、design、tasks、delta spec |
| `security/` | 審計報告、威脅模型、發佈閘 |

## 邊界同非目標

- **只限 macOS。** Linux 用唔到 `vz`，腳本會直接拒絕。
- **預設無 Docker。** Rootless containerd 係文檔化嘅 unlock，唔係預設。
- **預設無可寫共享。** 單一 `~/lima-shared/out` 可寫掛載要先批准。
- **唔管 secrets。** VM 內唔放憑證；token 屬於你嘅 agent 工具。
- **唔係 CI runner。** 唔會提供 self-hosted macOS runner；E2E 係人手一步，transcript 就係證據。

## 驗證模型

| 層 | 指令 | 證明咩 |
|---|---|---|
| 靜態 | `tests/self-verify.sh` | 合約、模板、文檔、repo 衛生完整 |
| Provisioning | `limactl template validate` | 模板結構合法 |
| 執行期 | `verify-vm.sh` | live VM 真正執行到邊界 |
| 人 | PR checklist | 有人睇過上面三項 |

冇執行期證據嘅「完成」，skill、文檔、review checklist 一律唔收貨。
