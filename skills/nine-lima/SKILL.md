---
name: nine-lima
description: 喺 macOS 建立、啟動、驗證、重啟或清理 hardened Lima VM（免 admin、單一唯讀掛載、純 NAT 出站）。當用戶講「幫我開個 VM」「起個 sandbox」「用 Lima 開 Ubuntu」「verify 個 VM」「重開／刪走個 VM」，或者要喺安全隔離環境跑 code、跑 agent、跑容器時使用。唔適用於 Linux/Windows host、Docker Desktop、雲端 VM。
---

# nine-lima — 用 repo 嘅加固方案建 VM（禁止自創 YAML）

呢個 skill 係一份**合約**，唔係教學。你嘅工作係揀啱 script、順序執行、交出證據。
所有 provisioning 已經寫好喺 repo，你**唔需要**（亦**唔准**）自己設計 Lima 設定。

## 支援平台

- macOS（`Darwin`）arm64 或 x86_64，Lima ≥ 2.3.0，免 admin。
- 其他平台：**即刻停**，講明只支援 macOS，唔好嘗試 half-setup。

## 五條硬規則（MUST / MUST NOT）

1. **MUST** 用 `scripts/create-vm.sh <vm-name>` 建立 VM。唔准自己寫、抄、改 `lima.yaml`，
   唔准用 `limactl start template:ubuntu` / `template:default` / `--set` 繞過。
2. **MUST** 保留唯讀掛載同預設 `hostLoopback: false`。任何放寬（writable mount、host
   loopback、bridged network、rootful containerd）都係 unlock，要先問人（見
   `references/unlock-policy.md`）。
3. **MUST** 跑 `scripts/verify-vm.sh <vm-name>`，並且要有 `0 failed` 先可以講「完成」。
   WARN 要原文報出嚟，唔准當 PASS。
4. **MUST NOT** 捏造結果、跳過驗證、貼摘要代替原始輸出、或者用「應該無問題」收尾。
5. **MUST NOT** 要求、打印、儲存任何 token / key / 密碼；亦唔准建議關防火牆、關 SIP、
   開 Mac 全盤寫入。

## 固定流程

```bash
# 0. 定位 repo 同環境（唔好假設路徑）
cd <nine-lima repo>
uname -s                      # 必須 Darwin
export PATH="$HOME/.local/bin:$PATH"
command -v limactl || echo MISSING

# 1. 只喺 limactl 真係缺失時安裝（pin 版本 + SHA256）
./scripts/install-lima.sh

# 2. 一鍵建立（唯一合法入口；需要時加 --cpus/--memory/--disk）
./scripts/create-vm.sh <vm-name>

# 3. 驗證（create-vm.sh 尾段會自動跑；另外獨立跑一次留證據）
./scripts/verify-vm.sh <vm-name>
```

- 用戶只講「要個 VM」：用預設資源，唔好自作主張加大。
- 用戶要跑 agent／tooling：建立後 `limactl shell <vm-name>` 即可，工具鏈已預裝。
- VM 已存在：`create-vm.sh` 會只啟動，唔會重建；要重建先經人同意再 `limactl delete`。

## 完成契約（交貨格式）

回報必須包含：

1. 執行過嘅命令（原文）。
2. `limactl list` 嘅該 VM 一行（名稱／狀態／driver）。
3. `verify-vm.sh` 最尾 `RESULT: N passed, M failed, K warned` 原文。
4. 若有 WARN：逐條 ID 解釋點解存在、影響咩、邊個批准。
5. 進入方法：`export PATH="$HOME/.local/bin:$PATH" && limactl shell <vm-name>`。

冇第 3 項 = **未完成**，唔准用「已完成」字眼。

## 失敗處理（唔准繞過）

| 情況 | 做法 |
|---|---|
| `uname -s` 唔係 Darwin | 停，講明平台唔支援 |
| `limactl` 缺失 | 跑 `install-lima.sh`；失敗就報錯，唔好轉用 brew／pkg |
| `limactl template validate` 失敗 | 報原文；**唔准**手改 YAML 令佢過 |
| VM 卡住 provisioning | 睇 `~/.lima/<vm>/serial.log` 尾 200 行，報錯；重試要經人同意 |
| `verify-vm.sh` 有 FAIL | 報 FAIL ID + 原文；修正後重跑，直至 0 failed |
| 用戶要求 writable mount／host loopback | 先讀 `references/unlock-policy.md`，提供替代方案，等人明確批准 |
| 網絡需要 proxy | 提出 `--allow-host-loopback` 嘅代價，等人決定；唔准靜靜改 template |

## 參考文件

- `references/commands.md` — 指令／flag／輸出對照表
- `references/unlock-policy.md` — 唯一允許嘅放寬清單同批准程序
- `references/troubleshooting.md` — 症狀 → 檢查 ID → 動作

## 唔准做（快速清單）

- ❌ 自己寫 `lima.yaml`、`*.yml`、或 `limactl start --set ...`
- ❌ `mounts: writable: true`（除咗 `~/lima-shared/out` + 人批准）
- ❌ `networks: [socket_vmnet]`、`vmType: qemu`、`containerd.system: true`
- ❌ 用 `curl | bash` 裝任何嘢
- ❌ 貼「應該得」／「理論上」／假輸出
