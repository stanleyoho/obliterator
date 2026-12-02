# Obliterator

從原始碼執行 CLI（`python3 cleaner.py …`）需要 macOS 和 Python 3.11 以上。垃圾桶操作另需 Apple Command Line Tools 的 `clang`，以及終端機能讀取使用者垃圾桶。掃描不需額外套件。

在工作區根目錄執行。

## 開啟 Mac App

開啟同目錄下 `dist/Obliterator.app`，即可在視窗選擇資料夾、掃描、篩選和勾選。掃描後，先用底部的「檢視待清理項目」核對選取內容，確認後才會移到垃圾桶。操作紀錄可個別還原，若原路徑已有檔案會保留兩邊。垃圾桶往返需要 macOS 允許 App 存取使用者垃圾桶。

Obliterator 需要搭載 Apple 晶片（arm64）且執行 macOS 14 以上的 Mac。App 已內含掃描引擎所需的 Python。

從原始碼建置 App 時，在本目錄執行 `./build-app.sh`。建置只支援 arm64，第一次建置需連網下載約 25 MB 的 Python runtime。預設快取為 `~/Library/Caches/obliterator-build`，可用 `OBLITERATOR_RUNTIME_CACHE` 指定其他目錄，或用 `OBLITERATOR_RUNTIME_URL` 指定下載網址。每次建置都會驗證 runtime 的 SHA-256。

AI 產物可從側欄檢視。一般可重建的測試產物可選取。瀏覽器隱藏目錄中的 Playwright 暫存和待確認的 AI 產物為唯讀，原始碼、指引、交付候選、憑證和瀏覽器登入資料受保護。App 列出的大小是檔案大小，實際空間回收仍取決於磁碟和垃圾桶狀態。

## 預覽

```zsh
python3 mac-file-cleaner/cleaner.py scan
python3 mac-file-cleaner/cleaner.py scan ~/Downloads ~/Documents --protect ~/Documents/Invoices
umask 077
python3 mac-file-cleaner/cleaner.py scan --format json > downloads-audit.json
```

報告列出邏輯容量、最大檔案、已超過 90 天的安裝檔、壓縮檔及重複群組。重複比對涵蓋 SHA-256、延伸屬性、權限、擁有者、群組、BSD flags 及存取控制清單（ACL）。內容相同但屬性不同的項目會在報告裡另外標示。硬連結、符號連結、封裝資料夾、受保護目錄和雲端未下載項目不列入重複清理。

容量為檔案的邏輯大小。APFS 共用區塊、硬連結與垃圾桶會影響實際可用空間。掃描遇到無法存取或有變更的項目時會列出問題。

## 將選中的檔案移到垃圾桶

```zsh
python3 mac-file-cleaner/cleaner.py trash "$HOME/Downloads/已核對的副本.zip" --report downloads-audit.json
```

同一輪清理請沿用同一份 JSON 報告。工具會顯示檔案大小和可保留的副本，重新核對內容及屬性，並要求在互動式終端機輸入 `TRASH`。若報告指出檔案屬於重複群組，至少要有一份可驗證的其他副本，才允許移動。另一輪掃描會依當時仍存在的檔案建立新報告。

若你已確認一個報告列出的壓縮檔、舊安裝檔或大型檔案可移動，可額外指定 `--candidate`。請先核對實際用途。大型檔案的門檻為 250 MiB。

移動成功後請保留終端機印出的還原指令。清空垃圾桶前，可用該指令移回原路徑。如果原路徑已有檔案，工具會拒絕覆寫。垃圾桶操作限家目錄所在磁碟區。

## 測試

```zsh
python3 -B -m unittest discover -s mac-file-cleaner -v
```

## 盤點 AI 與自動化產物

```zsh
python3 mac-file-cleaner/ai_audit.py /Users/<user>
python3 mac-file-cleaner/ai_audit.py /你的/專案路徑 --format json
```

只讀取檔案中繼資料和目錄標記。已知自動化產物目錄會列入盤點，憑證、備份、同步位置、應用程式套件和大多數隱藏資料夾會略過。重複候選依專案、名稱和大小辨識，內容仍需用一般掃描比對。這個指令只提供整理建議。

## LINE 優化

Obliterator 側欄的「App 優化 → LINE」專門處理 LINE for Mac 切換聊天室卡頓。背景與依據見 `docs/research/line-lag.md`。

- **健檢（唯讀）**：顯示 LINE 執行時間、記憶體、壓縮量，以及整機的實體記憶體、swap、記憶體壓力與家目錄磁碟剩餘。壓縮量讀不到時顯示「無法讀取」，不會當成 0。
- **建議重開**：（執行時間 ≥ 72 小時且壓縮量 ÷ 記憶體 ≥ 0.5）或記憶體壓力為警告以上。這些門檻來自研究報告的待驗證假說，尚未證實重開能改善卡頓。
- **重新啟動 LINE**：確認後讓 LINE 正常結束（等同 ⌘Q），最多等 20 秒；沒結束就停止，不會強制結束，也不會重開。結束後重新開啟 LINE，並顯示重開前後的記憶體與壓縮量。通話或傳送檔案中請勿使用。
- **清快取**：只顯示 LINE 內建的操作說明（設定 → 資料 → 快取資料 → 刪除）。Obliterator 不刪除、搬移或修改 LINE 的任何檔案，也不碰聊天記錄。
- **資料夾容量（唯讀）**：列出 `~/Library/Containers` 與 `~/Library/Group Containers` 內 LINE 的資料夾大小。LINE 的容器受 macOS 保護，沒授權時顯示「無權限，大小未知」。到系統設定「隱私權與安全性 → 完全取用磁碟」允許 Obliterator，授權後要重開 Obliterator；重新打包後可能要重新授權（ad-hoc 簽章，未驗證）。有項目讀不到時，大小會標「不完整」。

測試：

```zsh
T="${TMPDIR:-/tmp}"; swiftc -swift-version 6 app/LineOptimizer.swift app/tests/LineTests.swift -o "$T/ob-line-tests" && "$T/ob-line-tests"
T="${TMPDIR:-/tmp}"; swiftc -swift-version 6 app/EngineClient.swift app/HistoryStore.swift app/tests/HistoryTests.swift -o "$T/ob-history-tests" && "$T/ob-history-tests"
T="${TMPDIR:-/tmp}"; swiftc -swift-version 6 app/EngineClient.swift app/HistoryStore.swift app/tests/EnginePrivacyTests.swift -o "$T/ob-privacy-tests" && "$T/ob-privacy-tests"
T="${TMPDIR:-/tmp}"; swiftc -swift-version 6 app/EngineClient.swift app/HistoryStore.swift app/tests/LocalizationTests.swift -o "$T/ob-localization-tests" && "$T/ob-localization-tests"
python3 -B app/tests/check_localization.py
python3 -B app/tests/check_localization_selftest.py
```
