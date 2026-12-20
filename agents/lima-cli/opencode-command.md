---
description: 加固 Lima VM 一鍵開箱 — 建 VM / 驗證 / 設定（lima-cli skill）
---

請使用 **lima-cli skill** 處理以下任務。如果 skill 未載入，先用 skill tool 載入 `lima-cli`，然後嚴格按佢嘅指引執行（CWD 語義、VM 名預設 = 當前資料夾名、全 PASS 先算成功）。

任務：$ARGUMENTS

Agent 執行 lima-cli 時必須用 `--json`（v2 verb），失敗要引用 exit code，唔好 parse 人類文字。
