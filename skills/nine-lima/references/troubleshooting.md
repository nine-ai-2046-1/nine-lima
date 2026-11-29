# Troubleshooting（症狀 → 檢查 ID → 動作）

原則：先攞證據（原文 log），再改一樣，再驗證。唔准「試下關咗啲嘢」。

| 症狀 | 先睇 | 動作 |
|---|---|---|
| `limactl: command not found` | — | `export PATH="$HOME/.local/bin:$PATH"`；仍無就 `./scripts/install-lima.sh` |
| `limactl --version` 唔係 2.3.0 | — | 刪 `~/.local/lima-*` 再重裝；唔准用 brew 版混用 |
| `Hash 唔一致` | — | 下載被替換／版本已改；停手，通知人，唔好 `--insecure` |
| `limactl template validate` 失敗 | `V1-live-config` | 報原文；重跑 `create-vm.sh` 會覆蓋模板；唔准手改 |
| VM 卡 `PROVISIONING` | `tail -200 ~/.lima/<vm>/serial.log` | 多數係網路／apt 502；經人同意後刪 VM 重建 |
| 出站唔通 | `N1-outbound-https` | 直連被封 → 提 U3 `--allow-host-loopback`（要人批） |
| 寫入 `~/lima-shared` 成功 | `S2-shared-ro` | 嚴重：mount 設定被改；停用該 VM，重建 |
| Mac 出現 `.verify` | `S3-no-evil-file` | 即刻刪，重建 VM，寫 incident note |
| guest 見到 `~/.ssh` | `S4-no-ssh-keys` | 嚴重：重建；檢查 `loadDotSSHPubKeys` |
| guest 見到 `/Users/<name>` 其他目錄 | `S5-host-home-hidden` | 額外 mount 存在；移除後重建 |
| `V4-readonly-mount` FAIL | 同上 | 多咗 mount 或 writable=true；回復單一唯讀 mount |
| `V5-host-loopback` WARN | — | 確認係 U3 明批；否則重建返 false |
| `V9-template-provenance` FAIL | `~/.lima/<vm>/.nine-lima-meta` | 模板事後被改；重建 |
| `opencode` 裝唔到 | `T6-opencode` | npm registry 出站問題；重試上限 3 次，之後報錯 |
| `opencode`／pip 卡死，log 見 `192.168.x.x:7890` `Connection refused` | `N1-outbound-https` | host 有 loopback proxy（Clash 等）被 Lima 改寫帶入 guest。`create-vm.sh` 已會清 proxy 變數直連；如仍要 proxy，用 `--allow-host-loopback` 並開 proxy 監聽 LAN |
| `free-tts` SHA 不符 | `A1-free-tts-skill` | 上游改咗內容；停手，更新 pin 要另開 PR |
| VM 開機好慢／apt upgrade 卡 | — | `upgradePackages: true` 係設計；等，或 `tail serial.log` |
| 想改 VM 設定（RAM/CPU） | — | 唔可以 `limactl edit`；先 `limactl delete`（人批准）再 `create-vm.sh` 加 flag |

## 一定唔好做

- 唔好 `sudo`、唔好關 SIP／防火牆／FileVault 嚟「令佢work」
- 唔好加 `writable: true` 去令 build 過
- 唔好將 `verify-vm.sh` 改成永遠 PASS
- 唔好貼未經跑過嘅輸出
