# Obliterator

[English](README.md) | 繁體中文

Obliterator 是一個 macOS App，找出你可能不再需要的檔案（重複檔案、大型檔案、舊安裝檔、壓縮檔、AI 與自動化產物），把你勾選的項目移到垃圾桶，之後仍可還原。它也提供 LINE for Mac 健檢。Obliterator 不會直接刪除檔案。

> [!NOTE]
> 正式版只有 ad-hoc 簽章，**沒有經過 Apple 公證**，第一次開啟時 macOS 可能會阻擋。請看[第一次開啟](#第一次開啟)。

## 下載

1. 到[最新版本頁面](https://github.com/stanleyoho/obliterator/releases/latest)下載 `Obliterator-<version>.dmg`，例如 `Obliterator-1.0.0.dmg`。
2. 打開 DMG，把 Obliterator 拖到「**應用程式**」（Applications）。
3. 依照[第一次開啟](#第一次開啟)完成一次性的步驟。

要檢查下載的檔案是否完整，把同一個版本的 `.sha256` 檔放在 DMG 旁邊，然後執行：

```zsh
cd ~/Downloads
shasum -a 256 -c Obliterator-1.0.0.dmg.sha256
```

檔案完整時會印出 `Obliterator-1.0.0.dmg: OK`。請把 `1.0.0` 換成你下載的版本。

標記 `-rc` 的版本（例如 `v1.0.0-rc.1`）是 pre-release 測試版。一般使用者請下載最新的正式版。

Obliterator 只能在搭載 Apple 晶片（arm64）且執行 macOS 14 以上的 Mac 上使用。請看[系統需求](#系統需求)。

## 第一次開啟

Obliterator 只有 ad-hoc 簽章、**沒有經過 Apple 公證**，所以第一次開啟時 macOS 可能會出現警告。沒有公證的 App 本來就會這樣，不代表下載的檔案有問題。以下步驟依照 Apple 的說明[〈打開來自未識別開發者的 Mac App〉](https://support.apple.com/en-us/102445)。實測時，測試者在 macOS 27.0.1 的既有帳號下用 Chrome 下載 v1.0.0-rc.2，看到警告後成功開啟 App，執行掃描並看到結果。全新 Mac 或新帳號的首次開啟流程，以及權限提示，都尚未完整驗證。對話框原文尚未核對。

**macOS 15 以後**

1. 從「應用程式」打開 Obliterator。macOS 警告無法驗證這個 App 時，按「**完成**」，不要按「**丟到垃圾桶**」。
2. 打開「**系統設定 → 隱私權與安全性**」，捲到「**安全性**」，按 Obliterator 旁邊的「**強制打開**」（Open Anyway）。
3. 用密碼或 Touch ID 確認，再按「**打開**」。

**macOS 14**

在「應用程式」裡按住 Control 鍵點 Obliterator，選「**打開**」，再按一次「**打開**」。

**兩種方法都不行時**（例如 macOS 說「Obliterator 已損毀，無法打開」），在「終端機」清除隔離標記：

```zsh
xattr -dr com.apple.quarantine /Applications/Obliterator.app
```

只對從本專案[Releases 頁面](https://github.com/stanleyoho/obliterator/releases/latest)下載的 App 這樣做。這個指令會關掉 macOS 對這個 App 的一項安全檢查。

## 系統需求

- 搭載 Apple 晶片（arm64）的 Mac。不支援 Intel Mac。
- macOS 14 以上。
- App 已內含需要的 Python。只用 App 的話，不必安裝 Python。
- 從原始碼執行命令列工具需要 Python 3.11 以上。macOS 內建的 `/usr/bin/python3`（3.9）版本太舊。用命令列把檔案移到垃圾桶，另外需要 Apple Command Line Tools 的 `clang`。

## 使用方式

1. 按「**開始掃描**」掃描「下載項目」；或按「**選擇資料夾…**」選資料夾，在選擇視窗按「**掃描**」直接開始。掃描只會讀取檔案。
2. 在側欄瀏覽類別：「**全部項目**」「**重複檔案**」「**大型檔案**」「**舊安裝檔**」「**壓縮檔**」「**AI 與自動化產物**」「**受保護項目**」。可以搜尋、依大小或日期篩選，以及排序。
3. 勾選要清理的項目。
4. 按「**檢視待清理項目**」核對勾選內容。要在那裡按「**移到垃圾桶**」才會移動。移動前會再核對一次檔案。
5. 在「**操作紀錄**」可以個別還原已移動的項目。如果原路徑已經有檔案，會保留兩邊的檔案。

各類別的意思：

- **大型檔案**：250 MiB 以上的檔案。
- **舊安裝檔**：至少 90 天前的安裝檔。
- **重複檔案**：內容相同的檔案。每組至少要保留一份可驗證的副本；用「**保留這一份**」指定要留哪一份。內容相同但屬性不同（延伸屬性、權限、擁有者、群組、BSD flags 或存取控制清單 ACL）的項目會另外列出。硬連結、符號連結、封裝資料夾、受保護目錄和雲端未下載的項目，不會列入重複清理。
- **AI 與自動化產物**：一般可重建的測試產物可以勾選。瀏覽器隱藏目錄中的 Playwright 暫存，以及待確認的 AI 產物是唯讀。原始碼、指引、交付候選、憑證和瀏覽器登入資料受保護。

畫面上的大小是檔案的邏輯大小。實際能回收多少空間，取決於 APFS 共用區塊、硬連結，以及你是否清空垃圾桶。

**介面語言**：介面跟隨 macOS 的語言設定。App 的第一偏好語言是繁體中文時顯示繁體中文，其他語言一律顯示英文。

## 權限

- 第一次掃描「下載項目」「文件」「桌面」等資料夾時，macOS 可能會詢問 Obliterator 能否存取。請允許要掃描的資料夾。
- 移到垃圾桶與從垃圾桶還原，需要存取你的垃圾桶。
- LINE 資料夾容量需要「**完全取用磁碟**」權限。請看[LINE 優化](#line-優化)。
- 更新 Obliterator（替換 App）之後，因為 App 是 ad-hoc 簽章，macOS 可能會再次詢問這些權限。這點尚未驗證。

已給的權限可以在「**系統設定 → 隱私權與安全性**」移除。

## 資料與隱私

**網路**：掃描引擎不會自己連上網路。沒有帳號，沒有遙測。LINE 說明頁的連結只有你點了才會用瀏覽器打開。App 本身只會送出一種請求：預設開啟的更新檢查，最多每 24 小時一次（同時開兩個 App 時，各自可能檢查一次），向 `api.github.com` 送出 `GET` 讀取最新版本。GitHub 看得到你的連線 IP 與 `User-Agent` 標頭，其中含有 Obliterator 的版本號。不會送出任何檔案或個人資料。要關閉，請選 Obliterator →「**設定⋯**」（⌘,），取消勾選「**自動檢查更新**」；關閉後 App 不會送出任何請求。更新橫幅上的「**下載**」按鈕只有在你點擊時才會用瀏覽器打開網址。

**掃描讀什麼**：掃描讀取檔案的中繼資料（名稱、大小、日期、屬性）。為了找出重複檔案，也會讀取檔案內容計算 SHA-256。結果只留在你的 Mac 上。

**Obliterator 寫什麼**：為了讓你能還原檔案，Obliterator 在 `~/Library/Application Support/MacFileCleaner/` 保留操作紀錄：

- `trash-receipts.json`：每個移動過的項目的原路徑、在垃圾桶裡的路徑，以及用來確認還原的是同一個檔案的身分資訊。
- `Receipts/`：備援回條，主檔讀不到時用來重建操作紀錄。

這個資料夾只有你能存取：每次移動或還原前，Obliterator 會檢查它，權限過寬時收緊成 `0700`。紀錄檔每次寫入時設成 `0600`，讀取時不改權限。如果資料夾是符號連結、不是資料夾，或擁有者不是你，App 會提示操作紀錄資料夾不安全，拒絕移動與還原，也不寫入紀錄。掃描照常可用，因為掃描不使用操作紀錄資料夾。

App 和命令列工具都在你這個使用者的 Darwin 暫存目錄放一個鎖檔（不受 `TMPDIR` 影響），避免兩個垃圾桶操作同時進行。找不到這個目錄時，會拒絕移動或還原檔案。

**安全檢查的限制**：移動檔案前，Obliterator 會確認檔案仍和掃描結果相符，再請 macOS 依路徑移動。在檢查和移動之間，其他程式仍可能替換那個路徑上的檔案。移動之後，Obliterator 會驗證 macOS 放進垃圾桶的項目身分：

- 項目已移動但沒有可驗證的回條時，Obliterator 會請你到 Finder 的垃圾桶還原。
- 移動已驗證，但你指定保留的副本消失、變更或無法再次核對時，App 會顯示警告並保留回條，你可以從操作紀錄還原。

要刪除這些資料，請看[移除](#移除)。

## 移除

1. 結束 Obliterator。
2. 刪除 `/Applications/Obliterator.app`。
3. 刪除操作紀錄資料夾 `~/Library/Application Support/MacFileCleaner/`。這樣會失去還原紀錄；已經在垃圾桶裡的檔案不受影響。
4. 可以到「**系統設定 → 隱私權與安全性**」移除已給的權限。
5. 如果從原始碼建置過，也可以刪除 `~/Library/Caches/obliterator-build`。

## 命令列

在 repo 根目錄用 Python 3.11 以上執行命令列工具。在子指令前加 `--lang en` 或 `--lang zh-Hant` 指定訊息語言。沒有指定時，依序看 `LC_ALL`、`LC_MESSAGES`、`LANG` 中第一個有設定的值：值以 `zh_TW`、`zh_HK`、`zh_MO`、`zh-Hant` 或 `zh_Hant` 開頭時顯示繁體中文（例如 `zh_TW.UTF-8` 也算），其他一律英文。

### 掃描

```zsh
python3 cleaner.py scan
python3 cleaner.py scan ~/Downloads ~/Documents --protect ~/Documents/Invoices
R="$(mktemp -d)/downloads-audit.json"
(umask 077 && python3 cleaner.py scan ~/Downloads ~/Documents --protect ~/Documents/Invoices --format json > "$R")
```

沒有指定資料夾時，`scan` 掃描 `~/Downloads`。`--protect` 指定永遠不列入清理的資料夾。JSON 報告會列出你的檔案路徑，所以範例把它存在 `mktemp -d` 建立的新資料夾，並在子 shell 裡套用 `umask 077` 寫入：資料夾和報告都只有你能讀。在同一個終端機視窗裡，下方的 `trash` 沿用同一個 `"$R"`。

報告列出邏輯容量、最大檔案、超過 90 天的安裝檔、壓縮檔及重複群組。重複比對涵蓋 SHA-256、延伸屬性、權限、擁有者、群組、BSD flags 及 ACL；內容相同但屬性不同的項目另外列出。硬連結、符號連結、封裝資料夾、受保護目錄和雲端未下載的項目不列入重複清理。掃描時無法讀取或有變更的項目會列為問題，此時 `scan` 的回傳碼是 `1`。

命令列的 `scan` 不套用 App 對 AI 相關私密路徑的排除。只有逐一指定檔案並輸入 `TRASH`，才會移動檔案。

### 把檔案移到垃圾桶

```zsh
python3 cleaner.py trash "$HOME/Downloads/checked-copy.zip" --report "$R"
```

同一輪清理請沿用同一份 JSON 報告。工具會確認檔案仍是報告裡的同一個檔案、顯示檔案大小，並要求在互動式終端機輸入 `TRASH`。屬於重複群組的檔案，還會重新核對內容及屬性並顯示會保留的副本，要有另一份可驗證的副本才會移動。下一輪請重新掃描，取得新的報告。

如果你已確認報告列出的壓縮檔、舊安裝檔或大型檔案（250 MiB 以上）可以移動，加上 `--candidate`。這類檔案可能是唯一一份：工具只確認它和掃描時是同一個檔案（不重算內容），並提示沒有可保留的副本。請先核對檔案的實際用途。

垃圾桶操作只限家目錄所在的磁碟區。

### 還原

移動後，工具會印出還原指令（`python3 cleaner.py restore '<receipt>'`），請保留。清空垃圾桶前，執行這個指令可以把檔案移回原路徑。如果原路徑已經有檔案，工具會拒絕覆寫。

### 回傳碼 3

`trash` 回傳 `3` 表示檔案已移動，但需要你檢查：

- 你指定保留的副本無法驗證。工具會印出還原指令，並在 stderr 顯示警告；需要時用這個指令還原。
- macOS 已移動檔案，但沒有可驗證的回條。請到 Finder 的垃圾桶還原。

### AI 與自動化產物

```zsh
python3 ai_audit.py ~/Projects
python3 ai_audit.py ~/Projects --format json
```

`ai_audit.py` 只讀取檔案中繼資料和目錄標記。已知的自動化產物目錄會列入盤點；憑證、備份、同步位置、應用程式套件和大多數隱藏資料夾會略過。重複候選依專案、名稱和大小辨識，內容仍需用一般掃描比對。這個指令只提供整理建議，不會移動任何檔案。它也接受 `--lang en|zh-Hant`。

## LINE 優化

側欄的「**App 優化 → LINE**」專門處理 LINE for Mac 切換聊天室卡頓。背景與依據見 [docs/research/line-lag.md](docs/research/line-lag.md)。

- **健檢（唯讀）**：顯示 LINE 執行時間、記憶體、壓縮量，以及整機的實體記憶體、Swap 已用、記憶體壓力與家目錄磁碟剩餘。壓縮量讀不到時顯示「**無法讀取**」，不會當成 0。
- **建議重開**：（執行時間 ≥ 72 小時且壓縮量 ÷ 記憶體 ≥ 0.5）或記憶體壓力為警告以上時顯示。若壓力為警告以上、但有其他 App 佔用的記憶體比 LINE 多，單憑壓力不再建議重開，改提示重開 LINE 幫助有限，並列出最大的兩組（含背景程序）。這些門檻來自研究報告的待驗證假說，尚未證實重開能改善卡頓。
- **重新啟動 LINE**：確認後讓 LINE 正常結束（等同 ⌘Q），最多等 20 秒；沒結束就停止，不會強制結束，也不會重開。LINE 結束後，Obliterator 會重新開啟 LINE，並顯示重開前後的記憶體與壓縮量。通話或傳送檔案中請勿使用。
- **吃記憶體的 App（唯讀清單）**：和健檢一起取樣，列出最吃記憶體的 App（各 App 自己的程序的實體記憶體用量加總；不屬於任何 App 的背景程序依程序名稱列出並標示為背景程序）。只顯示前 8 組，其餘合成一行；讀不到的程序（其他使用者或系統）只計數、不計入加總。每個 App 有「**結束**」按鈕，確認後請 App 正常結束（等同 ⌘Q）：Obliterator 不會強制結束 App，也不會送出強制結束的訊號；App 10 秒內沒結束時，只會提示你去看該 App 的視窗。結束後顯示該 App 結束前的記憶體，以及結束前後的 Swap 已用與記憶體壓力。背景程序、Obliterator 自己、Finder 和 LINE 沒有結束按鈕（LINE 請用「**重新啟動 LINE**」）。程序名稱、路徑與記憶體只顯示在畫面上，不儲存也不外傳。
- **清快取**：只顯示 LINE 內建的操作說明（設定 → 資料 → 快取資料 → 刪除）。Obliterator 不刪除、搬移或修改 LINE 的任何檔案，也不碰聊天記錄。
- **LINE 資料夾容量（唯讀）**：列出 `~/Library/Containers` 與 `~/Library/Group Containers` 內 LINE 的資料夾大小。LINE 的容器受 macOS 保護：沒授權時顯示「**無權限，大小未知**」，其他原因讀不到時顯示「**無法讀取，大小未知**」。要看容量，到「**系統設定 → 隱私權與安全性 → 完全取用磁碟**」允許 Obliterator，再重開 Obliterator。更新後可能要重新授權（ad-hoc 簽章，未驗證）。有項目讀不到時，大小會標「不完整」。

## 從原始碼建置

建置需要搭載 Apple 晶片（arm64）、macOS 14 以上的 Mac，以及支援 Swift 6 的工具鏈和 `clang`（Xcode 或 Apple Command Line Tools）。可用 `swiftc --version` 確認，版本要是 Swift 6 以上。

```zsh
./build-app.sh
```

這會建置 `dist/Obliterator.app`。選項：`--version X.Y.Z`（或 `X.Y.Z-rc.N`）與 `--build N`。

第一次建置會連網下載約 25 MB 的 Python runtime，每次建置都會驗證它的 SHA-256。下載內容快取在 `~/Library/Caches/obliterator-build`。可以用 `OBLITERATOR_RUNTIME_CACHE` 指定其他快取資料夾，或用 `OBLITERATOR_RUNTIME_URL` 指定其他下載網址。

在 `dist/` 建置發行用的 DMG 和它的 `.sha256` 檔：

```zsh
scripts/package.sh --version 1.0.0
```

不要同時執行兩個打包。

## 測試

一次執行全部檢查（建置、Python 測試、Swift 測試程式、翻譯檢查、Release 腳本自測）：

```zsh
scripts/ci.sh
```

個別指令列在 [CONTRIBUTING.md](CONTRIBUTING.md#build-and-test)（英文）。

走查環境與自動畫面檢查見 [docs/ui-check.md](docs/ui-check.md)。

## 授權

[MIT](LICENSE)。App 內含的 Python runtime 依其各自的授權發布；請看 [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md)。

回報安全問題請看 [SECURITY.md](SECURITY.md)。參與開發請看 [CONTRIBUTING.md](CONTRIBUTING.md)。
