# Obliterator

需要 macOS 和 Python 3.11 以上。垃圾桶操作另需 Apple Command Line Tools 的 `clang`，以及終端機能讀取使用者垃圾桶。掃描不需額外套件。

在工作區根目錄執行。

## 開啟 Mac App

開啟同目錄下 `dist/Obliterator.app`，即可在視窗選擇資料夾、掃描、篩選和勾選。掃描後，先用底部的「檢視待清理項目」核對選取內容，確認後才會移到垃圾桶。操作紀錄可個別還原，若原路徑已有檔案會保留兩邊。垃圾桶往返需要 macOS 允許 App 存取使用者垃圾桶。

Obliterator 需要 macOS 14 以上和包裝時指定的 Python 3.11 以上執行檔。這份 App 使用本機的 Homebrew Python。若 Python 路徑有變，可在本目錄執行 `./build-app.sh` 重新打包，或用 `CLEANER_PYTHON=/absolute/path/to/python3 ./build-app.sh` 指定新路徑。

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
