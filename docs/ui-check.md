# 走查環境與自動畫面檢查

## 走查環境

執行 `scripts/ui-check/ui-check.sh launch [en|zh-Hant]` 啟動 App（預設英文）。合成家目錄的 Downloads 有 320 MiB 的 sample-footage.mov 與 42 MiB 的 sample-installer.dmg，App 結束後自動刪除。

走查只掃描合成家目錄，避免讀取私人檔案。本 repo 沒有資料庫複本可還原。LINE 頁顯示本機即時資料，走查只看數字、不截圖。

- 首頁按 Start Scan，應看到兩個樣本檔。
- 掃描結果勾選兩個檔案，應看到 2 selected。
- 按 Review Cleanup List，應看到 Confirm Move to Trash 與兩個檔案，按 Back 返回。
- 側欄按 History，應看到空的清理紀錄。
- App 選單按 Settings，應看到設定視窗。

執行腳本的終端機需要輔助使用與螢幕錄製權限，且不能有其他 FileCleaner 在跑。

### 自動畫面檢查

```bash
UI_CHECK_BASELINE=/tmp/ob-baseline.json scripts/ui-check/ui-check.sh baseline e94feb7
UI_CHECK_OUT=/tmp/ob-check UI_CHECK_BASELINE=/tmp/ob-baseline.json scripts/ui-check/ui-check.sh check
```

`ui-check.sh baseline` 接受 commit SHA，基準檔必須尚未存在。
`ui-check.sh check` 使用 UI_CHECK_OUT 與 UI_CHECK_BASELINE，選填 UI_CHECK_BASE_SHA 與 UI_CHECK_HEAD_SHA。
輸出位於 UI_CHECK_OUT 的 ui-check.json 與 ui-check/ 截圖資料夾；LINE 不截圖。
硬關卡為 `font-size`（小於 12pt，caption 與 footnote 例外）。
硬關卡也包含 `page-overflow`（非捲動區元素超出視窗）。
候選為 covered 與 misaligned，需要人工走查。
截斷（`truncated`）只靠走查。
一次約 130 秒（實測建立基準 127 秒、檢查 130 秒）。

### 截斷例外

目前沒有。

### 已知限制

只量英文 home、scan、confirm、history、line 三種尺寸及 settings 一次，另量繁體中文 scan 三種尺寸。
`font-size` 只量 AXStaticText，因此按鈕標題與輸入框字級不量，明確寫成 10pt 的文字會被當成 caption 放過。
字級只讀每段前 500 個 UTF-16 單位。
`page-overflow` 只看 AX 框，畫面實際裁切位置可能不同。
完全落在視窗外的元素不計入 `page-overflow`，靠走查。
LINE 頁數字隨本機狀態變動。
