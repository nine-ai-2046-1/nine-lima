# 05 - 常見問題與「逐樣解鎖」指南

> 貫徹方針：**「預設全封鎖，遇到阻礙先逐樣解鎖」**。
> 本文件記錄日常開發如果遇到限制，點樣用最安全嘅方式一步一步解開。

---

## ⛔ 核心場景：雙 VM 互通與 Web/WebSocket 服務（已移除 — 隔離優先）

> **Decision 5（NIN-273）：`hostLoopback` 統一 `false`，本場景作廢。**
> 原設計用 `hostLoopback: true` 令兩 VM 經 `host.lima.internal` 互通，但
> 這會同時打開 guest → host loopback 全部端口嘅通道（審計 F-05），與
> 「預設全封鎖」方針衝突 — **隔離優先**。新模板已實測：guest 連
> `host.lima.internal:<port>` 一律000（verify canary A）。
>
> 需要 VM 互聯時嘅替代方向（未實作，有需要先立 issue）：guest↔guest
> 直連要用顯式 port forward 或共享掛載，唔好為此重開 hostLoopback。

<details>
<summary>舊記錄（hostLoopback: true 時代，僅供參考）</summary>

### 需求目標：
- VM 1（`oc1`）運行 Server（監聽端口 **7001**）。
- VM 2（`oc2`）運行 Server/Client（監聽端口 **7002**）。
- **要求**：
  1. Mac 主機可以連到 7001 同 7002。
  2. VM 2 可以連到 VM 1 的 7001，VM 1 可以連到 VM 2 的 7002。
  3. **極高安全防禦**：同一 WiFi 局域網（Intranet）及公網（Public Internet）**絕對連唔到**。

### 設定方式（已作廢 — 舊模板先至有）：
在兩個 VM 的 `lima.yaml` 中配置：
```yaml
networkOpts:
  hostLoopback: true   # ⚠️ 新模板禁用：會連帶開放 guest→host loopback
```

### 連線位址一覽表（舊）：

| 連線方向 | 請求目標位址 | 協議 | 說明 |
|---|---|---|---|
| **Mac ➔ VM 1** | `http://127.0.0.1:7001` 或 `ws://127.0.0.1:7001` | HTTP / WebSocket | 直接連線，零 Proxy |
| **Mac ➔ VM 2** | `http://127.0.0.1:7002` 或 `ws://127.0.0.1:7002` | HTTP / WebSocket | 直接連線，零 Proxy |
| **VM 2 ➔ VM 1**| `http://host.lima.internal:7001` 或 `ws://host.lima.internal:7001` | HTTP / WebSocket | 經由本機內部通道直達 |
| **VM 1 ➔ VM 2**| `http://host.lima.internal:7002` 或 `ws://host.lima.internal:7002` | HTTP / WebSocket | 經由本機內部通道直達 |
| **外部 WiFi / LAN** | ❌ `http://<你的LAN_IP>:7001` 或 `7002` | 全部被拒絕 | 物理級防禦，綁定 `127.0.0.1` |

</details>

### ✅ 現行替代：host Clash 經窄路 proxy（NIN-273，已實測）

Guest 出站要用 host 唔使開 hostLoopback — 經一條 ssh -R 窄路：

```
guest curl → 127.0.0.1:<port> (guest loopback, ssh -R 隧道)
           → host relay127.0.0.1:7891 (過濾 SSRF fence：只准公網目標)
           → host Clash 127.0.0.1:<port>
```

- `create-vm <名> --proxy <port>`（1-65535，**冇預設值、唔 auto-detect**
  — Decision 2026-12-02）：全部出站自動經此路，斷咗
  **大聲 fail 唔會靜默直連**（anti-leak）。
- `start-vm <名> --proxy <port>` (NIN-291): the documented way to START an
  existing VM — same flag contract; without the flag it starts with direct
  network and clears any stale guest proxy config (tunnel + relay torn down).
- 唔傳 `--proxy`（absent）：直連，零 proxy env 殘留。
- 狀態/修復：`lima-cli proxy status|ensure|sync-env <名>`。

---

## Filesystem unlock requests are rejected by the hardened baseline

The supported NIN-265 baseline has exactly one host-backed mount:

```yaml
mountType: virtiofs
mounts:
  - location: "~/lima-shared"
    writable: false
```

Do not add a writable `out` mount, mount a host project path, enable Docker or
containerd, or add SMB/NFS/SSHFS shares. These changes would cross the host or
LAN filesystem boundary and cause `lima-cli verify-vm <name>` to fail. Copy an
artifact out with an explicit, reviewed host-side operation instead of adding a
writable mount. The VM's own disk remains writable.

The template masks unused SMB, NFS, Docker, Podman, and containerd services and
runs `nine-lima-filesystem-posture.service` at boot. The guard verifies one
read-only virtiofs share and rejects network filesystem mounts and prohibited
commands. Runtime root can still change guest configuration, so this control is
not a claim against a guest-root attacker; NIN-268 removes runtime sudo/root.

```bash
# Read-only verification; no host-share modification is required.
lima-cli verify-vm <name>
limactl shell <name> -- /usr/local/sbin/nine-lima-filesystem-posture
```

---

## 🛠️ 常見問題排查 (FAQ)

### Q1: 終端機提示 `limactl: command not found`？
**解答**：因為沒有 admin 權限，程序安裝在個人目錄。請確保終端載入了路徑：
```bash
export PATH="$HOME/.local/bin:$PATH"
```
（已寫入 `~/.zshrc`，通常重新打開終端即可自動生效）。

### Q2: 關閉 Terminal 後，VM 會不會自己死咗？
**解答**：唔會。Lima 的 VM 由後台 `hostagent` 進程維護，關閉 Terminal 不會中斷 VM。只要 Mac 沒有關機或睡眠，VM 會一直在後台運行。

### Q3: 怎樣完全關閉 VM 以省電？
```bash
lima-cli stop oc1
lima-cli stop oc2
```
這是薄轉 `limactl stop`。官方 `lima stop` 仍然唔會停 VM。政策啟動用 `lima-cli start-vm`，唔好用 `lima-cli start`（後者只係 `limactl start`，唔跑 marker → ensure → converge → sync-env）。

### Q4: 怎樣驗證安全防禦是否依然生效？
任何時候都可以執行測試套件進行全方位檢查：
```bash
bash ~/lima-shared/verify-security.sh
```
若全部通過，即表示安全邊界固若金湯。
