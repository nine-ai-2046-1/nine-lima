# nine-lima — 用家指南

以任務為本。以下指令全部喺 macOS + Lima 2.3.0 實跑過。

## 前置條件

- macOS（Apple Silicon 或 Intel），唔需要 admin 密碼。
- 約 6 GB 空閒磁碟（Ubuntu 映像＋一個可用 VM；thin provisioning）。
- 出站 HTTPS 正常。如果公司網強制 proxy，先睇「放寬邊界」。
- Terminal 要載入 `$HOME/.local/bin`：

```bash
export PATH="$HOME/.local/bin:$PATH"
```

## 免 admin 安裝 Lima

```bash
git clone https://github.com/nine-ai-2046-1/nine-lima.git
cd nine-lima
./scripts/install-lima.sh
```

- 下載 `lima-2.3.0-Darwin-<arch>.tar.gz`，用該架構嘅 hardcoded SHA256 校驗，再同官方
  `SHA256SUMS` 交叉核對，最後解壓到 `~/.local/lima-2.3.0/`，將 `limactl`／`lima` link 入
  `~/.local/bin`。
- Hash 唔一致就停。唔准繞過。
- 已裝過再跑都安全（idempotent）。

## 建立 VM

```bash
./scripts/create-vm.sh <vm-name>
```

一條命令：裝加固模板 → 起 VM → 加 `free-tts` skill（pin commit + SHA256）→ 記 provenance
→ 自動驗證。

選項：

| 選項 | 意思 |
|---|---|
| `--cpus N` | vCPU 數 |
| `--memory SIZE` | 例如 `4GiB`、`8GiB` |
| `--disk SIZE` | 磁碟容量 GiB（thin provisioned） |
| `--skip-tts-skill` | 唔下載 free-tts skill |
| `--allow-host-loopback` | 解鎖 guest → Mac `127.0.0.1`（見下；會印警告） |
| `-h`、`--help` | 用法 |

例子：

```bash
./scripts/create-vm.sh work                       # 預設
./scripts/create-vm.sh builder --cpus 4 --memory 8GiB --disk 60
./scripts/create-vm.sh offline --skip-tts-skill   # 唔碰第三方下載
```

同名 VM 已存在：只會啟動，唔會重建。要改 CPU／RAM／磁碟，必須 delete 再 create
（會銷毀 VM 磁碟）。

## 進入 VM 開工

```bash
export PATH="$HOME/.local/bin:$PATH"
limactl shell <vm-name>        # 互動 Ubuntu shell
limactl shell <vm-name> -- node -v     # 由 macOS 單次執行
```

- VM 內嘅 `~` 係 VM 自己嘅虛擬磁碟，**唔係**你 Mac 嘅 home。
- 預裝：`node`、`npm`、`npx`、`python3`、`pip3`、`git`、`opencode`、`edge-tts`。
- 想快啲：`echo "alias vm='limactl shell work'" >> ~/.zshrc`。

## 檔案點樣入、點樣出

| 方向 | 方法 |
|---|---|
| Mac → VM | 放入 `~/lima-shared/`（guest 內唯讀），再喺 guest `cp -r /Users/<mac-user>/lima-shared/proj ~/proj` |
| Mac → VM（一次性） | `limactl copy ./file.txt <vm>:~/file.txt` |
| VM → Mac | 預設無可寫共享；用 stdout，或申請 `out/` unlock |
| 直接拉 | 喺 VM 內 `git clone`（出站網絡正常） |

`~/.ssh`、`~/Documents`、`~/Desktop` 同其他主機路徑，guest 一律見唔到——呢個係設計。

## 驗證安全邊界

```bash
./scripts/verify-vm.sh <vm-name>
```

- 逐個檢查 ID 印一行（`V5-host-loopback`、`S2-shared-ro`、`T6-opencode`…），最尾
  `RESULT: N passed, M failed, K warned`。
- 有任何 FAIL，exit code 非零。
- 可信嘅係你親自跑嘅輸出；agent 寫嘅摘要唔算證據。

## 放寬邊界（unlock）

以下每一項都要你明確講「可以」，做完要重新驗證。

| Unlock | 做法 | 暴露咩 |
|---|---|---|
| 可寫輸出資料夾 | 加一個 mount `~/lima-shared/out`、`writable: true` | guest 只可以改嗰個資料夾 |
| 掂 Mac loopback | `./scripts/create-vm.sh <vm> --allow-host-loopback` | guest 內任何程式可連 Mac 所有 `127.0.0.1` 服務 |
| 額外唯讀代碼目錄 | 多加一個 mount、`writable: false` | guest 可讀該目錄 |
| Rootless 容器 | template `containerd.user: true`、`system: false` | guest 內多個容器 runtime |
| 加大資源 | `--cpus`、`--memory`、`--disk` | Mac 嘅 RAM／磁碟 |

永遠唔接受：整個 home 目錄 writable、bridged 網絡、rootful containerd、
`forwardAgent: true`、`vmType: qemu`。

## 停止、重開、刪除

```bash
limactl stop <vm-name>      # 釋放 RAM
limactl start <vm-name>     # 恢復
limactl delete <vm-name>    # 銷毀虛擬磁碟同所有資料
```

`limactl delete` 不可逆。先備份 VM 內產物（複製去 `~/lima-shared/out` 或 `limactl copy` 出嚟）。

## 快速排錯

| 症狀 | 處理 |
|---|---|
| `limactl: command not found` | `export PATH="$HOME/.local/bin:$PATH"` |
| 安裝時 `Hash 唔一致` | 停手；下載唔係 pinned release |
| VM 卡 `PROVISIONING` | `tail -200 ~/.lima/<vm>/serial.log`；重試要經批准 |
| `N1-outbound-https` FAIL | 網絡封直連；討論 loopback unlock |
| `S2-shared-ro` FAIL | 唯讀 mount 被改 — 重建 VM |
| 之後想改 CPU／RAM | delete + recreate，唔可以原地改 |

完整表：`skills/nine-lima/references/troubleshooting.md`。
