# Unlock Policy（唯一允許嘅放寬）

原則：**預設全封鎖，遇到阻礙先逐樣解鎖，一次只開一樣，開完要驗。**

## 批准程序（每一步都要）

1. 講清楚而家邊個檢查／功能做唔到，貼原始錯誤。
2. 講最少有邊 2 個替代方案（通常係「複製入 VM」取代「共享目錄」）。
3. 講解鎖後**具體暴露咩**（邊個路徑、邊個 port、邊個服務）。
4. 等用戶明確講「可以」／「批准」。冇明確批准 = 唔准做。
5. 解鎖後即刻跑 `verify-vm.sh`，將新出現嘅 WARN 原文報出。
6. 喺回報記錄：批准人、時間、解鎖項、驗證結果。

## 允許清單（只有呢啲）

| # | 解鎖 | 命令／做法 | 暴露 | 可逆 |
|---|---|---|---|---|
| U1 | 唯讀共享目錄 | 預設，唔算解鎖 | — | — |
| U2 | 可寫輸出目錄 | 只加 `~/lima-shared/out` 一個 writable mount，其他保持唯讀 | guest 可改 `out/` 內容 | 是（移除 mount／重啟） |
| U3 | Guest → Mac loopback | `./scripts/create-vm.sh <name> --allow-host-loopback` | VM 內任何程式可連 Mac 所有 127.0.0.1 服務（代理、DB、內部 API） | 是（改回 false 重建） |
| U4 | 額外唯讀代碼目錄 | 單獨 mount 一個目錄，`writable: false` | guest 可讀該目錄全部內容 | 是 |
| U5 | Rootless 容器 | template `containerd.user: true`、`system: false` | guest 內多一個容器 runtime | 是 |
| U6 | 加大資源 | `--cpus`／`--memory`／`--disk` | 佔用 Mac RAM／磁碟 | 是 |

## 一律拒絕（唔准做，唔准「技術上可行」就做）

- ❌ 掛載 `~`、`~/Documents`、`~/Desktop`、`/` 做 writable
- ❌ `vmType: qemu`（QEMU CVE 面）
- ❌ `networks: [socket_vmnet]`／bridged／public IP
- ❌ `containerd.system: true`（rootful daemon）
- ❌ `ssh.forwardAgent: true`、`loadDotSSHPubKeys: true`
- ❌ `hostLoopback: true` 但當成「正常設定」（只可以係 U3 明批）
- ❌ 用 `limactl edit` 改現有 VM 設定（要改就重建，經批准）
- ❌ 任何 `curl | bash` 安裝方式

## 拒絕時嘅話術（照抄可）

> 呢個要求等於將 Mac 全個 home 目錄開放畀 VM 寫入，一旦 VM 內有惡意 code，
> 你嘅文件、憑證、SSH key 都會暴露。我做唔到。
> 替代方案：將要處理嘅檔案放入 `~/lima-shared`（唯讀），輸出寫去 `~/lima-shared/out`（要你批准 U2）。
