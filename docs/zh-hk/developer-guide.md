# nine-lima — 開發者指南

## Repo 結構

```
docs/{en,zh-hk}/       功能 · 用家 · 開發者 · 伺服器設定
openspec/              project.md + changes/nin-233-agent-skill/{proposal,design,tasks,specs}
scripts/               install-lima · create-vm · verify-vm · install-skill
skills/nine-lima/      agent 合約（SKILL.md + references/）
templates/             hardened.yaml（唯一 source of truth）
tests/                 self-verify.sh（靜態防線，CI 同一套）
security/              審計報告（en + zh-hk）
.github/workflows/     只做靜態驗證（Linux runner，唔起 VM）
```

## 腳本合約

| 腳本 | 輸入 | 保證 | 幾時失敗 |
|---|---|---|---|
| `install-lima.sh` | `LIMA_VERSION` 環境變數（預設 2.3.0） | Tarball 對應 hardcoded per-arch SHA256，再同官方 sums 交叉核對 | 非 Darwin、未知架構、digest 不符 |
| `create-vm.sh` | `<vm-name>` + flags | 裝 repo 模板（舊版備份）、驗證、起 VM、pin skill、寫 provenance、跑驗證 | 無 `limactl`、缺模板、opt-in patch 失敗、下載或 digest 失敗 |
| `verify-vm.sh` | `<vm-name>` | 每個檢查 ID 一行、`RESULT:` 摘要、任何 FAIL 都非零 exit | VM 未行、任何檢查 FAIL |
| `install-skill.sh` | `--link`、`--target`、`--all`、`--list` | 可重複安裝到 opencode/claude/cursor（全域或 project） | 未知 target、缺 SKILL.md |
| `tests/self-verify.sh` | 無 | 靜態斷言，印 `SELF-VERIFY: PASS/FAIL` | 任何不變式、parity、PII、secret 檢查失敗 |

合約規則：

1. 全部 `bash` + `set -euo pipefail`，要行得通 macOS bash 3.2。
2. 唔准 `curl | bash`；每個下載都 pin 住、驗完先用。
3. 腳本輸出用廣東話；檢查 ID 係 ASCII 而且穩定，等 docs 同 tests 對得上。
4. `create-vm.sh` 尾段必須 call `verify-vm.sh`；未驗證嘅 VM 當未建立。

## 模板改動政策

- `templates/hardened.yaml` 係唯一 VM 定義。唔准抄入 docs 或 skill。
- 改佢要連帶：喺當前 OpenSpec change 寫 design note、喺 `verify-vm.sh` 加／改檢查、
  喺 `tests/self-verify.sh` 加對應斷言。
- 放寬預設（`hostLoopback`、mounts、`containerd`、networks）屬於安全改動：要更新審計
  finding 同發佈閘，唔係普通改 code。
- `minimumLimaVersion` 要同 `install-lima.sh` pin 嘅版本一致。

## 驗證同測試

```bash
./tests/self-verify.sh       # 靜態，唔需要 macOS
./scripts/verify-vm.sh <vm>  # 執行期，要 macOS + VM
```

靜態覆蓋：bash 語法、可選 shellcheck、YAML parse、模板不變式、pin 存在、skill 合約文字、
docs parity（檔案集＋heading 數）、flag parity、檢查 ID parity、舊 guide 目錄已移除、
PII 同 secret pattern、`.gitignore`、spec 存在。

靜態覆蓋唔到：provisioning 行為、mount 真正執行、出站網絡、工具版本。呢啲靠 E2E 同
transcript。

加檢查：喺 `verify-vm.sh` 開一個 ID，喺 `docs/en/server-setup.md` 同
`docs/zh-hk/server-setup.md` 加落表，parity test 會幫你守住。

## Spec 流程

OpenSpec，配 pstack 閘：

1. **explore** → `proposal.md` 講清問題，同唔做會爛咩。
2. **spec** → 寫 code 之前先寫 `specs/<capability>/spec.md` delta，用
   `SHALL`/`MUST`/`MUST NOT` 同 `WHEN/THEN` scenario。
3. **build** → 喺 branch 實作；`design.md` 記選項同否決理由。
4. **verify** → 靜態＋執行期證據，兩樣都要原文貼。
5. **review** → 零上下文 reviewer 對住 acceptance criteria 查 skill 文字。

保守規則：requirement 冇 scenario = 冇測試 = 唔算 requirement。

## 文檔責任

| 文檔 | 擁有 | 唔可以重複 |
|---|---|---|
| `functional.md` | 能力、架構、安全模型、限制 | 逐步指令 |
| `user-guide.md` | 所有操作程序同 flags | 內部設計理由 |
| `developer-guide.md` | 合約、政策、測試、發佈流程 | 操作程序 |
| `server-setup.md` | guest 端 provisioning、版本、檢查 ID、生命週期 | 主機安裝步驟 |

雙語規則：`docs/en/` 同 `docs/zh-hk/` 檔案名一樣、`##` section 數目一樣；廣東話版可以
調整例子，但唔可以漏內容。

## 發佈 checklist

- [ ] `tests/self-verify.sh` → `SELF-VERIFY: PASS`
- [ ] macOS E2E：`create-vm.sh` + `verify-vm.sh` → `0 failed`，transcript 已附
- [ ] 安全審計 checklist 全綠，或每個紅項有 owner 同日期
- [ ] 無 PII、無 secret、無舊 guide 目錄連結
- [ ] PR 描述連去 Linear issue 同 spec change
- [ ] 版本 pin 無變，或有意圖地 bump（Lima、free-tts）

## 貢獻規則

- 每個 issue 一條 branch（`baobao2046/nin-<n>-<slug>`），PR 入 `main`，唔准直推。
- 每個 PR 一個邏輯改動；唔准將模板加固同文檔重寫撈埋，除非 issue 要求。
- 唔准為咗 CI 綠而放寬檢查；修正原因。
- 加 dependency、daemon、network listener 一定要有 audit note。
- 報錯要帶檢查 ID 同原文；截圖散文唔算證據。
