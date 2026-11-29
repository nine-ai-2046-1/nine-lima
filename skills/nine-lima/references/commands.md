# 指令對照表

## Repo scripts（唯一合法路徑）

| 目的 | 指令 | 重要輸出 |
|---|---|---|
| 裝 Lima（免 admin） | `./scripts/install-lima.sh` | `limactl version 2.3.0`、SHA256 match |
| 建 / 啟動 VM | `./scripts/create-vm.sh <name>` | `limactl template validate` 通過、`🎉 開箱完成` |
| 驗證 | `./scripts/verify-vm.sh <name>` | `RESULT: N passed, 0 failed, K warned` |
| 裝 skill 落 agent | `./scripts/install-skill.sh [--link]` | 印出 target 路徑 |
| 靜態自檢（CI 同一套） | `./tests/self-verify.sh` | `SELF-VERIFY: PASS` |

## create-vm.sh flags

| Flag | 作用 | 預設 |
|---|---|---|
| `--cpus N` | vCPU 數 | template 預設 |
| `--memory SIZE` | 例如 `4GiB` | template 預設 |
| `--disk SIZE` | 磁碟 GiB（thin） | 100GiB |
| `--skip-tts-skill` | 唔裝 free-tts skill | 會裝 |
| `--allow-host-loopback` | 解鎖 guest→Mac 127.0.0.1（有風險，要人批） | 封鎖 |

## 允許嘅 limactl 指令（讀／生命週期）

| 目的 | 指令 |
|---|---|
| 列出 VM | `limactl list` |
| 進入 shell | `limactl shell <name>` |
| 單次執行 | `limactl shell <name> -- bash -lc '<cmd>'` |
| 傳檔入 VM | `limactl copy <local> <name>:~/<path>` |
| 停止 | `limactl stop <name>` |
| 啟動 | `limactl start <name>` |
| 刪除（要先經人同意） | `limactl delete <name>` |
| 驗證 template | `limactl template validate ~/.lima/_templates/hardened.yaml` |
| 睇 log | `tail -200 ~/.lima/<name>/serial.log` |

## 禁止嘅 limactl 用法

- `limactl start template:default` / `template:ubuntu` / 任何非 `template:hardened`
- `limactl start --set ...`（繞過 repo template）
- `limactl edit`（等同手改 YAML）
- `limactl shell --sync`（TOCTOU 風險，見 audit `A-02`）

## 常用驗證 ID（報錯要quote ID）

`V0-state`、`V1-live-config`、`V2-vz-driver`、`V3-no-bridge`、`V4-readonly-mount`、
`V5-host-loopback`、`V6-ssh-hardening`、`V7-ssh-loopback`、`V8-containerd-off`、
`V9-template-provenance`、`S1-vm-disk`、`S2-shared-ro`、`S3-no-evil-file`、
`S4-no-ssh-keys`、`S5-host-home-hidden`、`N1-outbound-https`、`N2-dns`、
`T1-node`…`T8-git`、`A1-free-tts-skill`
