# LINE for Mac 切換聊天室卡頓研究報告

> 研究日期：2026-12-01  
> 目標環境：macOS 27.0.1（Build `26A434`）、Mac14,9（Apple M2 Pro, `arm64`）、16 GiB RAM（`17179869184` bytes）、LINE for Mac `26.6.0`（Build `4004`, Universal `x86_64` + `arm64`, Bundle ID `jp.naver.line.mac`）  
> 研究對象：評估 LINE 切換聊天室卡頓成因，以及 **Obliterator**（非沙盒、只移到垃圾桶、可還原）是否能安全介入協助。

---

## 結論

1. **切換聊天室卡頓最可能不是單純「快取檔案太大」，而是「長時間運行下的高記憶體壓縮／換頁」疊加「加密 SQLite 查詢」與「Qt 6 / QtQuick 元件重建」所致**：
   - 本機實測顯示，LINE 主程序（`PID 704`）已連續運行 **4 天 13 小時以上**（`04-13:38:09`），佔用 `1422M` 記憶體，但其中 **`1398M`（約 98.3%）已被 macOS 壓縮**（`CMPRS`），實體常駐記憶體僅剩約 `40 MB`（RSS `41104 KB`），累計缺頁中斷超過 **3,902 萬次**（`FAULTS 39022542`、`PAGEINS 409059`）；同時整機 16 GB 記憶體已使用 `15G`、僅餘 `128M` 未使用，壓縮器佔 `5308M`、系統 Swap 高達 `2970730` 次 swapin / `4603476` 次 swapout。
   - **推論**：在記憶體幾乎全數被壓縮／換頁的狀態下，每次切換聊天室都必須把分散的記憶體頁解壓並讀回，再加上 LINE 採用加密 SQLite（`wxSQLite` / `SQLite3-Encryption`）與 QtQuick/QML 異質訊息元件（含 34.6 MB 的 `libskottie` Lottie 動畫引擎），單靠刪除磁碟上的圖片快取無法根治卡頓。
2. **LINE 資料與快取同處於受系統保護的沙盒容器內，直接從外部刪檔風險極高**：
   - LINE 的設定、加密聊天資料庫（`db/<uid>.edb`）與可重建快取（`Cache/`）皆位於 `~/Library/Containers/jp.naver.line.mac/Data/` 下，另有 App Group 容器 `~/Library/Group Containers/VUTU7AKEUR.jp.naver.line.mac/` 供主程式與 `ShareExt.appex` 共用。
   - 依 Apple 官方規範，macOS 14 Sonoma 起第三方讀取其他 App 的 Data Container 受 TCC（`SystemPolicyAppData`）攔截；macOS 15 Sequoia 起 App Group Containers 更進一步受系統完整性保護（SIP）限制。本機無授權環境下用 `ls`、`du` 讀取兩處皆直接回傳 `Operation not permitted`。
3. **對 Obliterator 的總體建議**：
   - **不要做「外部刪除或搬移 LINE 容器內快取」**（與運行中資料庫競態、破壞「移到垃圾桶可安全還原」保證、且可能誤傷與 `Cache/` 同根的 `Data/` 狀態）。
   - **若要對接此需求，只考慮「唯讀 App 容器容量盤點＋引導使用 LINE 內建清理」**，前提是必須先解決 Obliterator 目前使用 ad-hoc 簽章導致 TCC 權限（Full Disk Access / App Data）無法穩定保存的問題，且僅在獲得使用者明確授權後讀取容器大小。
   - **使用者現在不用寫程式就能做的最高效改善**：先完整結束重啟 LINE 釋放壓縮記憶體、關閉聊天設定中的「顯示建議貼圖」與自動播放媒體、使用 LINE 內建「設定 → 資料 → 快取資料 → 刪除」，並檢視整機 16 GB 記憶體壓力。

---

## 卡頓原因

依可能性由高到低排序，以下區分「可驗證事實」與「推論」：

### 1. 長時間未重啟導致記憶體幾乎全數被壓縮／換頁（可能性：最高｜可信度：高）

- **實測證據**：
  本機 `sysctl`、`ps`、`top -l 1` 與 `vm_stat` 實測輸出如下：

```text
$ sysctl hw.memsize hw.model machdep.cpu.brand_string && sw_vers
hw.memsize: 17179869184
hw.model: Mac14,9
machdep.cpu.brand_string: Apple M2 Pro
ProductName:		macOS
ProductVersion:		27.0.1
BuildVersion:		26A434

$ pgrep -fl LINE
704 /Applications/LINE.app/Contents/MacOS/LINE
4440 /Applications/LINE.app/Contents/Frameworks/LineCall.app/Contents/MacOS/LineCall
56228 /Applications/LINE.app/Contents/XPCServices/LINE.SeekPreviewService.xpc/Contents/MacOS/LINE.SeekPreviewService
56229 /Applications/LINE.app/Contents/XPCServices/LINE.MediaService.xpc/Contents/MacOS/LINE.MediaService

$ ps -p 704,4440,56228,56229 -o pid,ppid,etime,%cpu,%mem,rss,vsz,comm
  PID  PPID     ELAPSED  %CPU %MEM    RSS      VSZ COMM
  704     1 04-13:38:09   0.1  0.2  41104 494714768 /Applications/LINE.app/Conte
 4440     1 04-13:34:02   0.1  0.1  18992 489864208 /Applications/LINE.app/Conte
56228     1    20:28:23   0.0  0.1  12304 488924512 /Applications/LINE.app/Conte
56229     1    20:28:23   0.0  0.1  13344 488921280 /Applications/LINE.app/Conte

$ top -l 1 -pid 704
PhysMem: 15G used (3838M wired, 5308M compressor), 128M unused.
VM: 569T vsize, 57G framework vsize, 2970730(0) swapins, 4603476(0) swapouts.
PID  COMMAND %CPU TIME     #TH #WQ #PORTS MEM   PURG CMPRS PGRP PPID STATE    BOOSTS    %CPU_ME %CPU_OTHRS UID FAULTS   COW MSGSENT MSGRECV SYSBSD   SYSMACH   CSW      PAGEINS IDLEW
704  LINE    0.0  02:50:39 31  3   706    1422M 0B   1398M 704  1    sleeping *0[15846] 0.00000 0.00000    501 39022542 847 9449184 2595634 76118151 100158342 39269988 409059  31795
```

- **推論**：LINE 累計執行超過 4.5 天，整體記憶體達 `1422M` 且 `PURG 0B`（沒有標記為可隨系統壓力丟棄的 purgeable memory），其中 `1398M` 落入壓縮區、真正留在未壓縮實體記憶體的 RSS 僅 `41104 KB`（約 40 MB）。在整機 16 GB RAM 僅剩 `128M` 可用且已有大量 Swap 的情況下，點擊切換不同聊天室需讀取對應的 QML 狀態、訊息資料與圖像緩衝，會立刻觸發大量頁面解壓與 page-in，造成體感明顯停頓。

### 2. 加密 SQLite 資料庫碎片化與 WAL 讀取退化（可能性：高｜可信度：中～高）

- **實證證據**：
  - 本機 `/Applications/LINE.app/Contents/PlugIns/sqldrivers/libqsqlite.dylib` 與 `/Applications/LINE.app/Contents/Resources/opensource_notice.txt` 明確揭露 LINE Desktop 使用加密版 SQLite（`SQLite3-Encryption (WXwindows)` / `wxSQLite`）：

```text
$ grep -iE 'sqlite|qt-6' /Applications/LINE.app/Contents/Resources/opensource_notice.txt | head -n 10
SQLite3-Encryption (WXwindows)
https://github.com/darkman66/SQLite3-Encryption
https://doc.qt.io/qt-6/licenses-used-in-qt.html#qt-core
...
SQLite3-Encryption NOTICE
SQLite
wxSQLite
(OSSNotice-LINE-Client_line-qt-desktop (Mac)_26.4.1_260820)
```

  - 本機二進位 `strings /Applications/LINE.app/Contents/MacOS/LINE` 含有 `SELECT pw=sqlite_crypt(?1,pw)...`、`PRAGMA vacuum_db.synchronous=OFF`、`[DB] fail in sqlite_open` 等字樣。
  - 外部開發者實測紀錄（[GitHub issue #39](https://github.com/che-telegram-mcp/plugin-upgrade/issues/39)）指出 macOS LINE 主資料庫為加密的 `<uid>.edb`，並搭配 `-wal` 與 `-shm` 檔運作（範例大小約 452 MB）：
    > 「LINE 本機資料庫：加密，無法直接讀. 位置： `~/Library/Containers/jp.naver.line.mac/Data/Library/Containers/jp.naver.line/Data/db/` （帳號hash 以 `<uid>` 表示）. ... `<uid>.edb` （主資料庫，另有 `-wal` 、 `-shm` ）, 452,182,016...」
  - SQLite 官方文件說明長期增刪與未即時合併之 WAL 對讀取效能的影響：
    - [SQLite VACUUM 官方文件](https://www.sqlite.org/lang_vacuum.html)：`"Frequent inserts, updates, and deletes can cause the database file to become fragmented — where data for a single table or index is scattered around the database file. Running VACUUM ensures that each table and index is largely stored contiguously within the database file."`
    - [SQLite WAL 官方文件](https://www.sqlite.org/wal.html)：`"On the other hand, read performance deteriorates as the WAL file grows in size since each reader must check the WAL file for the content and the time needed to check the WAL file is proportional to the size of the WAL file."`
- **推論**：切換聊天室時必須查詢該聊天室近期訊息、成員資訊、已讀與相簿索引；當加密 `.edb` 長期累積造成頁面碎片化或 `-wal` 累積未 checkpoint，疊加逐頁加解密開銷，會直接拉長查詢延遲。（*註：本機 `.edb` 與 `-wal` 實際體積因 TCC 權限阻擋而標記「未驗證」。*）

### 3. Qt 6 / QtQuick QML 異質訊息 Delegate 重建與動畫／圖形負載（可能性：高｜可信度：中～高）

- **實證證據**：
  - 本機 `/Applications/LINE.app/Contents/Frameworks/` 包含完整 Qt 6 Quick／QML／Shader／Multimedia 框架，以及 `34,666,416` bytes（約 33 MiB）的 `libskottie.1.dylib`（Skia Lottie 動畫渲染器）。
  - 本機 `LINE` 二進位字串顯示聊天視圖 `ChatMessageView`（`ChatMessageView.cpp`）內掛載 30 種以上專屬訊息 Delegate 元件（如 `ChatRecvStickerDelegateWidget`、`ChatRecvMultipleImageDelegateWidget`、`ChatRecvFlexCarouselDelegateWidget`、`ChatRecvVideoDelegateWidget`、`ChatRecvHugeUrlPreviewDelegateWidget` 等）以及 `data://lottie/...` 動畫資源：

```text
$ ls -lh /Applications/LINE.app/Contents/Frameworks/libskottie.1.dylib
-rwxr-xr-x  1 root  wheel    33M 11月  3 11:35 /Applications/LINE.app/Contents/Frameworks/libskottie.1.dylib
```

  - Qt 6 官方文件對 `ListView` 效能的說明（[Qt 6 ListView](https://doc.qt.io/qt-6/qml-qtquick-listview.html)）：
    > `"If you wish to create delegates outside of the view geometry for performance reasons, you probably want to use the cacheBuffer property instead."`
- **推論**：在含有大量貼圖、多圖、Flex 卡片或連結預覽的聊天室之間切換時，QtQuick 必須快速銷毀／回收或重新實例化大量異質 QML Delegate 與圖片紋理，若正好遇上記憶體解壓縮，會放大主執行緒卡頓感。

### 4. 磁碟快取累積與背景貼圖聯想／媒體預覽負載（可能性：中｜可信度：中）

- **實證證據**：
  - LINE 官方支援中心（[help.line.me](https://help.line.me/line/?contentId=20005079)）明載：
    > `"When you use LINE regularly, cached data and chat history data start to build up, which can cause the app to run slowly."`
  - 本機 `LINE` 二進位字串顯示具有獨立的自動建議貼圖資料庫與功能開關（`[DB] auto-suggest path, %s`、`desktop.settingchats.desc.autosuggeststickers`）、GIF 自動播放（`desktop.settingchats.desc.autoplaygifs`），且 `LINE.SeekPreviewService.xpc`（PID `56228`）與 `LINE.MediaService.xpc`（PID `56229`）在背景常駐超過 20 小時。
- **推論**：當聊天室切換伴隨大量舊縮圖讀取、GIF／影片自動預覽或輸入框初始化載入建議貼圖資料庫時，可能造成短暫 I/O 與計算排隊。（*註：本機快取檔案數量與實際大小因 TCC 阻擋標記「未驗證」。*）

### 5. 已排除之低可能性原因：Rosetta 2 架構轉譯（可信度：高）

- **實證證據**：`uname -m` 回傳 `arm64`，而 `file /Applications/LINE.app/Contents/MacOS/LINE` 確認為包含 `arm64` 的 Universal binary：

```text
$ file /Applications/LINE.app/Contents/MacOS/LINE
/Applications/LINE.app/Contents/MacOS/LINE: Mach-O universal binary with 2 architectures: [x86_64:Mach-O 64-bit executable x86_64] [arm64]
```

- 在 Apple M2 Pro 上預設以原生 `arm64` 執行，並非透過 Rosetta 2 轉譯造成卡頓。

---

## 資料夾表

> **重要限制說明**：本機實測讀取 `~/Library/Containers/jp.naver.line.mac/Data` 與 `~/Library/Group Containers/VUTU7AKEUR.jp.naver.line.mac` 皆遭系統 TCC 拒絕（`Operation not permitted`）。下表路徑與結構係綜合本機 `LINE.app` 二進位字串、Entitlements 及外部技術紀錄整理；**本機實機各子目錄存在與否與實際容量皆屬「未驗證」**。

| 路徑／項目 | 性質與推測內容 | 可否安全重建 | 刪除後果（對話遺失／需重登） | 來源依據 |
| --- | --- | --- | --- | --- |
| `~/Library/Containers/jp.naver.line.mac/Data/` | LINE 沙盒容器根目錄，同時包含資料庫、設定與快取 | **不可整包刪除** | 會同時清掉本機資料庫與登入工作階段；依 [LINE Help](https://help.line.me/line/ios/categoryId/20000138/pc?lang=en) `"Deleted chat histories cannot be restored."` | 本機 `codesign`（`app-sandbox = true`）、[GitHub #39](https://github.com/che-telegram-mcp/plugin-upgrade/issues/39) |
| `.../Data/Library/Containers/jp.naver.line/Data/db/` | 加密本機資料庫 `<uid>.edb`（含 `-wal`、`-shm`）、`album_<uid>.edb`、`chatStats_<uid>.edb` | **不可重建**（伺服器僅保留有限期間同步） | **會遺失未同步或純本機的聊天紀錄**，並可能破壞帳號完整性檢查（二進位字串 `[AUTH] validate storage integrity!`）導致須重新登入 | [GitHub #39](https://github.com/che-telegram-mcp/plugin-upgrade/issues/39)、本機 `LINE` 二進位字串 |
| `.../Data/Library/Containers/jp.naver.line/Data/Cache/`（對應二進位 `Data/Cache/`） | 圖片縮圖、預覽圖、暫存檔與部分相簿／聊天快取 | **可重建快取**（建議由 LINE 內建清除觸發） | 文字對話不會遺失；但若圖片／檔案已過 LINE 伺服器保存期限，清除後無法再載入 | [Qiita 紀錄](https://qiita.com/shge/items/d73db7d55c7075c7426a)、本機二進位 `Data/Cache/` 與 `[CacheMigrationManager]`、[LINE Help](https://help.line.me/line/?contentId=20005079) |
| `.../Data/Library/Containers/jp.naver.line/Data/Sticker/`（未實機確認） | 已下載的貼圖原始圖檔／動畫檔 | **可從伺服器重新下載** | 對話與購買紀錄不遺失，但使用貼圖時需重新下載（外部來源未詳載最新 26.6.0 是否全存於此，標「未驗證」） | 外部社群紀錄、`LINE` 二進位 `/Sticker` 字串 |
| `~/Library/Containers/jp.naver.line.mac/Data/Library/Preferences/` 等設定與認證資料 | 偏好設定、登入工作階段資料、建議貼圖索引（`auto-suggest`） | **部分可重建，認證資料不可隨意刪除** | 刪除偏好或認證狀態可能造成**需要重新登入**（或重置設定），實機檔案清單「未驗證」 | 本機 `LINE` 二進位 `[AUTH]` 與 `[AutoSuggest]` 字串 |
| `~/Library/Group Containers/VUTU7AKEUR.jp.naver.line.mac/` + Keychain Access Group | 由 `LINE.app` 與 `ShareExt.appex` 共享之 App Group 容器；Entitlements 亦宣告同名的 `keychain-access-groups` | **不可隨意外部刪除** | 可能影響分享擴充套件、共享快取或與認證相關之資料（實際內部檔案因 TCC/SIP 阻擋「未驗證」） | 本機 `codesign -d --entitlements - /Applications/LINE.app`、[Apple App Group 文件](https://developer.apple.com/documentation/security/accessing_app_group_containers_in_your_existing_macos_app) |
| `/Applications/LINE.app` | 應用程式本體（Qt 6、`libskottie`、`LineCall.app`、XPCServices） | 重新安裝即可重建 | 只讀執行碼，不含使用者聊天資料 | 本機 `ls -la /Applications/LINE.app/Contents` |

---

## LINE 內建清理

結合 LINE 官方支援中心說明與本機 `LINE` 26.6.0 二進位反查（`tab_data` 介面元件字串），LINE 電腦版「設定 → 資料」頁面實際包含 **三個** 清除相關按鈕：

1. **快取資料（`btClearCachedData`）— 安全、推薦**
   - **路徑**：LINE 主選單左下角齒輪（設定）→ **設定（Settings）** → **資料（Data）** → **快取資料（Cached data）** → **刪除（Delete）**。
   - **依據**：[help.line.me/line/?contentId=20005079](https://help.line.me/line/?contentId=20005079) 與 [categoryId/20000139/pc?lang=en](https://help.line.me/line/ios/categoryId/20000139/pc?lang=en)：
     > `"- Deleting your cached data will not delete other data, such as your chat history."`
     > `"1. Click Settings icon at the bottom of the main menu > Settings. 2. Click Data. 3. Under \"Cached data\", tap Delete."`
   - **清除內容**：暫存圖片、暫存檔案、縮圖等（對應二進位內 `[ImageCacheStorage] Clear Cache All` 等呼叫）。
   - **注意事項**：不刪文字對話、不需重登；但**已過 LINE 伺服器保存期限的照片、影片或檔案**，清除本機快取後將無法重新下載檢視。

2. **相簿快取（`btClearAlbumCachedData`）— 獨立選項（26.6.0 介面實測細節標「未驗證」）**
   - **依據**：本機 `LINE` 26.6.0 二進位在 `tab_data` 下明確列有 `btClearAlbumCachedData` 以及 `settings.deletedata.menu.albumcache`、`settings.deletedata.desc.clearalbumcache`、`settings.data.desc.clearallalbumcache` 等字串，顯示相簿快取與一般聊天快取在程式內部有各自對應的清除函式（亦可見 `[CacheMigrationManager] resetAlbumCache`）。
   - **影響推論**：清除相簿在本機的暫存快取（相簿本身仍存放於 LINE 伺服器，重新開啟相簿時會再載入；實際 UI 文案待實機點選核對）。

3. **聊天記錄（`btClearLocalChatHistory`）— 危險、不要誤按**
   - **路徑**：設定 → 資料 → 聊天記錄（Chat history）→ 刪除（Delete）。
   - **依據**：[help.line.me/line/ios/categoryId/20000138/pc?lang=en](https://help.line.me/line/ios/categoryId/20000138/pc?lang=en)：
     > `"Deleted chat histories cannot be restored."`
   - **影響**：永久刪除電腦端已儲存的聊天記錄（對應二進位 `[ChatService] clear chat history`），無法復原。

---

## 存取限制

### 1. macOS TCC 保護其他 App 的 Data Container（macOS 14 Sonoma 起）

- 自 macOS Sonoma（14）起，系統透過 TCC（`kTCCServiceSystemPolicyAppData` / MDM 服務鍵 `SystemPolicyAppData`）保護沙盒 App 的 Data Container，未獲授權的第三方程序嘗試讀取 `~/Library/Containers/<bundle-id>/Data` 時會遭到阻擋或觸發系統同意提示。
- 相關官方來源：
  - [Apple Developer: PrivacyPreferencesPolicyControl.Services](https://developer.apple.com/documentation/devicemanagement/privacypreferencespolicycontrol/services)：`"Specifies the policies for the app to access the data of other apps."`
  - [Apple Developer: NSAppDataUsageDescription](https://developer.apple.com/documentation/bundleresources/information-property-list/nsappdatausagedescription)：`"A message that tells people why the app needs to access files in other apps' sandbox containers."`
  - [WWDC23 Session 10053 — What's new in privacy](https://developer.apple.com/videos/play/wwdc2023/10053/)：`"For backup utilities or disk-management tools that have already been granted Full Disk Access, no additional prompt will be shown at time of access, since people have already chosen to allow these apps access to all files."`
  - [The Eclectic Light Company (Howard Oakley)](https://eclecticlight.co/2025/03/12/why-all-this-privacy-protection-an-overview/) 亦整理了為何 POSIX 權限／ACL 不足以隔離同使用者權限下的不同 App 資料，必須由 TCC 介入控管。

### 2. macOS 15 Sequoia 起 Group Containers 受 SIP 保護

- 依 [Apple Developer: Accessing app group containers in your existing macOS app](https://developer.apple.com/documentation/security/accessing_app_group_containers_in_your_existing_macos_app)：
  > `"In macOS 15 and later, app group containers offer System Integrity Protection for your app's local files even if the app doesn't have the App Sandbox capability. These app group containers limit access by apps that aren't in the app group."`
- 相關背景可參閱 [Protecting local app data using containers on macOS](https://developer.apple.com/documentation/security/protecting-local-app-data-using-containers-on-macos) 與 [Michael Tsai: Group Container Names in Sequoia](https://mjtsai.com/blog/2024/09/11/group-container-names-in-sequoia/)（記錄 Sequoia 對未合規或外部存取 Group Container 觸發 `"... would like to access data from other apps"` 提示之行為）。

### 3. 本機實測結果

在未授予終端機「完全取用磁碟權限」的執行環境下，直接讀取 LINE 兩個容器目錄皆遭系統拒絕：

```text
$ ls -la ~/Library/Containers/jp.naver.line.mac/Data ~/Library/Group\ Containers/VUTU7AKEUR.jp.naver.line.mac
/Users/<user>/Library/Containers/jp.naver.line.mac/Data:
total 0
ls: /Users/<user>/Library/Containers/jp.naver.line.mac/Data: Operation not permitted

/Users/<user>/Library/Group Containers/VUTU7AKEUR.jp.naver.line.mac:
total 0
ls: /Users/<user>/Library/Group Containers/VUTU7AKEUR.jp.naver.line.mac: Operation not permitted

$ du -sh ~/Library/Containers/jp.naver.line.mac/Data ~/Library/Group\ Containers/VUTU7AKEUR.jp.naver.line.mac 2>&1
du: /Users/<user>/Library/Containers/jp.naver.line.mac/Data: Operation not permitted
du: /Users/<user>/Library/Group Containers/VUTU7AKEUR.jp.naver.line.mac: Operation not permitted
```

### 4. Obliterator 若要做相關功能的前提

檢視本專案現況（[build-app.sh](file:///Users/<user>/<workspace>/build-app.sh)、[cleaner.py](file:///Users/<user>/<workspace>/cleaner.py)、[app_engine.py](file:///Users/<user>/<workspace>/app_engine.py) 與 `dist/Obliterator.app/Contents/Info.plist`）：
- `dist/Obliterator.app` 目前為 **非沙盒** 且採用 **ad-hoc 簽章**（`codesign --force --sign -`），`Info.plist` 僅宣告桌面／文件／下載／外接磁碟權限說明，沒有 `NSAppDataUsageDescription`。
- `cleaner.py` 的 `SYSTEM` 清單明確將 `~/Library` 列為系統保護路徑，任何掃描皆不得將其列為可搬移候選。

因此，Obliterator 若要存取（甚至僅唯讀統計）其他 App 容器，必須滿足以下前提：
1. **穩定的程式碼簽章身份**：ad-hoc 簽章在每次執行 `./build-app.sh` 重建後會變更程式雜湊（CDHash），導致 macOS TCC 權限（完全取用磁碟權限或 App Data 同意）失效或反覆重問；必須改用穩定的簽章憑證。
2. **使用者明確授權 TCC 權限**：由使用者在「系統設定 → 隱私權與安全性 → 完全取用磁碟」手動開啟 Obliterator（以避開逐一容器彈窗），或在 `Info.plist` 加入 `NSAppDataUsageDescription` 走單一 App Data 授權提示；而對於 Sequoia+ 受 SIP 保護的 `Group Containers`（`VUTU7AKEUR.jp.naver.line.mac`），不屬於該 App Group 的第三方 App 仍可能受限制，不能假設必然可讀可寫。
3. **釐清「移到垃圾桶＋可還原」的衝突（若涉及寫入）**：若強行將運行中 App 的容器檔案移到 `~/.Trash`，除了與 LINE 併發競爭損毀資料風險外，還原寫回受 TCC/SIP 保護的容器路徑也會受權限阻擋或與 LINE 重建的檔案衝突。

---

## 基線查證

逐條查證主線基線（`spec.md`「已知資料」共 6 項）：

1. **本機進程、記憶體與 Framework 基線**：**確認（並更正即時變動數值）**
   - 基線稱：`ps -p 704` → ELAPSED `04-13:12:53`；`top -l 1 -pid 704` → MEM `1433M`、#TH 47；`sysctl hw.memsize` → 16 GB；`LINE.app/Contents/Frameworks` 含 QtQuick、QtQml。
   - 本次實測（2026-12-01）：PID 仍為 `704`，`ELAPSED` 更新為 `04-13:38:09`；`top -l 1 -pid 704` 更新為 `MEM 1422M`、**`CMPRS 1398M`**、`#TH 31`（由基線 47 降為 31）；`sysctl hw.memsize` 為 `17179869184`（16 GiB）無誤；`LINE.app/Contents/Frameworks` 確實包含 `QtQuick.framework`、`QtQml.framework`（及 Qt 6 相關模組與 `libskottie.1.dylib`）。來源：本節上文 `ps`、`top`、`sysctl`、`ls` 實測輸出。

2. **官方 LINE 清除快取說明（`contentId=20005079`）**：**確認**
   - 基線稱：官方 <https://help.line.me/line?contentId=20005079> 「Clearing cached data to make LINE run faster」：Settings → Data → Cached data → Delete；「will not delete other data, such as your chat history」。
   - 查證結果：完全相符。透過網頁搜尋取得 [help.line.me/?contentId=20005079](https://help.line.me/line/?contentId=20005079) 與 [categoryId/20000139/pc?lang=en](https://help.line.me/line/ios/categoryId/20000139/pc?lang=en) 原文：`"Deleting your cached data will not delete other data, such as your chat history."` 及 `Settings > Data > Cached data > Delete`（同時補充本機二進位另顯示有獨立的相簿快取清除按鈕 `btClearAlbumCachedData` 與危險的聊天記錄刪除按鈕 `btClearLocalChatHistory`）。

3. **opticlear.app 文章與「無獨立快取資料夾」說法**：**未驗證（原網頁查無索引），且「無獨立快取資料夾」部分更正**
   - 基線稱：`opticlear.app` 的文章說 LINE 沒有獨立的快取資料夾，快取和聊天資料混放，「Don't delete the whole data folder」。
   - 查證結果：以 `site:opticlear.app` 及精確字串 `"Don't delete the whole data folder"` 搜尋皆未在公開索引中查獲該文章，故**該文章原文標記「未驗證」**。同時依本機 `LINE` 二進位字串（`Data/Cache/`、`[CacheMigrationManager]`、`btClearAlbumCachedData`）與外部紀錄（[Qiita](https://qiita.com/shge/items/d73db7d55c7075c7426a) 的 `.../Data/Cache`、[GitHub #39](https://github.com/che-telegram-mcp/plugin-upgrade/issues/39) 的 `.../Data/db/`），**更正**「沒有獨立快取資料夾」的說法——LINE 內部確實分有 `Data/Cache/` 等子目錄，並非完全混成一包；但因它們全部共居於 `.../jp.naver.line/Data/` 下，所以「不可直接刪除整個 `Data` 資料夾／容器」的核心警告仍然成立。

4. **本機讀取 LINE 容器權限受阻**：**確認**
   - 基線稱：`~/Library/Containers/jp.naver.line.mac/Data` 與 `~/Library/Group Containers/VUTU7AKEUR.jp.naver.line.mac` 用 `ls`、`du` 讀取 → `Operation not permitted`。
   - 查證結果：本機實測 `ls -la` 與 `du -sh` 均照實輸出 `Operation not permitted`（詳見「存取限制」輸出區塊）。

5. **WWDC23 Session 10053 與 macOS Sequoia Group Containers SIP 保護**：**確認（並更正／補充可驗證官方來源）**
   - 基線稱：WWDC23 session 10053 指 Sonoma 起存取其他 App data container 會要求同意，已有完全取用磁碟權限的工具不會再跳提示；Sequoia 起 Group Containers 受 SIP 保護（引自 `developer.apple.com/forums/thread/756701`）。
   - 查證結果：
     - WWDC23 Session 10053（[developer.apple.com/videos/play/wwdc2023/10053/](https://developer.apple.com/videos/play/wwdc2023/10053/)）**確認**，原文：`"For backup utilities or disk-management tools that have already been granted Full Disk Access, no additional prompt will be shown at time of access, since people have already chosen to allow these apps access to all files."`
     - Sequoia Group Containers 受 SIP 保護之技術事實**確認**，但原引用的 `developer.apple.com/forums/thread/756701` 在公開搜尋索引中查無原文內容（該論壇連結標「未驗證」）；已由 Apple 官方文件（[accessing_app_group_containers_in_your_existing_macos_app](https://developer.apple.com/documentation/security/accessing_app_group_containers_in_your_existing_macos_app)）直接**確認**：`"In macOS 15 and later, app group containers offer System Integrity Protection for your app's local files even if the app doesn't have the App Sandbox capability."`

6. **基線初步建議（不做 LINE 快取刪除，改做唯讀盤點並引導內建清理）**：**確認方向，並補充必要前提**
   - 基線稱：不做「LINE 快取刪除」；改做唯讀的「App 容器容量盤點」，並引導使用者用 LINE 內建清除。
   - 查證結果：**確認**此方向最符合 Obliterator「不損資料、可還原」的定位；但補充查證指出：即使只是唯讀「App 容器容量盤點」，依現行 Obliterator 的 `~/Library` 保護策略與 ad-hoc 簽章現況，仍須滿足「穩定簽章＋使用者授權 TCC（Full Disk Access／App Data）」才能讀取容器大小，並非開箱立即可讀。

---

## 對 Obliterator 的建議

> 以下僅列建議與前提，不涉及程式碼或模組實作設計細節。

### 建議做什麼

1. **維持一般磁碟清理作為主軸，協助降低整機記憶體／Swap 壓力**
   - 本機 16 GB 機器處於高記憶體壓縮與高 Swap 狀態，保持充足的 SSD 可用空間對 macOS 虛擬記憶體與壓縮交換至關重要；Obliterator 現有的大型檔案、舊安裝檔與重複檔清理已能安全貢獻於此。
2. **將「唯讀 App 容器容量盤點＋內建清理引導」列為有條件的後續候選項目**
   - 若未來決定支援針對通訊軟體的診斷協助，應僅止於**唯讀計算各 App 容器佔用容量**，並在介面呈現「請使用 LINE 內建：設定 → 資料 → 快取資料 → 刪除」的清楚步驟與防呆提醒（警告勿點「聊天歷史記錄 → 刪除」）。
   - **前提條件**：僅能在取得使用者明確授予 TCC 權限（Full Disk Access 或 App Data），且打包流程改用穩定簽章憑證後才具可行性；對無法讀取的容器則明確顯示「未授權讀取」而非誤報為 0 bytes。

### 建議不做什麼

1. **不做「從外部刪除／搬移 LINE 快取或容器檔案」**
   - LINE 快取與加密聊天資料庫（`db/<uid>.edb`）同位於 `.../jp.naver.line/Data/` 下，且檔案名稱與快取失效邏輯屬於私有實作，沒有官方穩定的外部清理契約。
   - Obliterator 的核心保證是「只移到垃圾桶、可還原」；但將運作中的 App 容器檔案移入 `~/.Trash` 可能與 LINE 發生併發競態（尤其 WAL/SHM 檔），且事後還原回受 TCC/SIP 保護的容器路徑極易受阻或覆蓋衝突。
2. **不放寬 `cleaner.py` 對 `~/Library` 的預設全域保護**
   - 繼續把 `~/Library` 排除在可勾選移至垃圾桶的範圍之外，防止一般掃描將 App 資料庫、Keychain 或偏好檔列為可清理大型檔案。
3. **不對 LINE 執行自動強制結束或對加密 `.edb` 執行 `VACUUM`**
   - 強行對使用 `wxSQLite` 加密的運行中資料庫進行外部寫入或強制殺行程有高度損毀資料庫之虞。

---

## 使用者現在可做

不需寫任何程式、也不需更動系統權限，Stanley 現在可以立即依序做這四件事：

1. **完整結束並重開 LINE（預期最有感）**
   - 用 `Cmd + Q`（或 LINE 左下角選單 → 退出）完整關閉已連跑 4 天半的 LINE，再重新開啟。
   - **作用**：立即清空目前高達 `1422M` 且 98% 處於壓縮狀態（`CMPRS 1398M`）的記憶體累積與 3,900 萬次缺頁負擔，讓切換聊天室暫時回到輕量狀態。
2. **關閉消耗資源與觸發本地查詢的聊天功能**
   - 在 LINE **設定 → 聊天** 中，將 **「顯示建議貼圖」** 關閉（減少每次切換與輸入對 `auto-suggest` 本地 SQLite 資料庫的即時查詢）。
   - 在同頁面視需要關閉 **「自動播放 GIF」／影片自動播放**，減少切換至多媒體群組時 `QtQuick` 與 `MediaService.xpc` 的即時解碼尖峰。
3. **執行 LINE 內建的快取清除（安全、不刪對話）**
   - 在 LINE **設定 → 資料 → 快取資料 → 刪除**（參考 [官方說明](https://help.line.me/line/?contentId=20005079)）。
   - 可一併檢查同頁面的相簿快取清除項目；⚠️ **務必看清不要按到「聊天歷史記錄 → 刪除」**（刪除後無法復原）。
4. **釋放整機記憶體壓力（針對 16 GB RAM 環境）**
   - 本機目前 `PhysMem: 15G used`、`5308M compressor`、僅餘 `128M` 可用記憶體。建議關閉長期閒置的瀏覽器分頁或高記憶體背景軟體，能直接減少 macOS 把 LINE 記憶體頁壓縮與 swap out 的頻率，比單純清理 LINE 磁碟快取更能從根本改善切換卡頓。

---

## 未驗證清單

| 未驗證項目 | 為何未驗證 | 驗證方法 |
| --- | --- | --- |
| 本機 `~/Library/Containers/jp.naver.line.mac/Data` 與 `~/Library/Group Containers/VUTU7AKEUR.jp.naver.line.mac` 內實際檔案清單與容量（含 `Cache/`、`Sticker/`、`db/<uid>.edb` 與 `-wal` 大小） | 執行環境無完全取用磁碟權限，遭 macOS TCC 阻擋（`Operation not permitted`） | 在 Finder 按 `Cmd + Shift + G` 直接開啟該路徑檢視（Finder 具系統層存取），或在系統設定暫時授予終端機「完全取用磁碟」後執行唯讀的 `du -sh` 與 `ls -lh` |
| LINE 26.6.0 UI 上「設定 → 資料」三個按鈕（含 `btClearAlbumCachedData`）的繁中確切名稱與清除前後實際釋放空間 | 依限制不操作、不修改／清理 LINE 實機狀態與檔案 | 開啟 LINE「設定 → 資料」對照介面文字，並在授權可讀容器的環境下記錄點擊「刪除快取」前後的 `Data/Cache/` 容量變化 |
| `opticlear.app` 原文網頁內容與 `"Don't delete the whole data folder"` 原句 | 以 `site:opticlear.app` 及原句搜尋公開索引皆無紀錄 | 在具外網的瀏覽器直接造訪 `opticlear.app` 站內搜尋 LINE 相關文章核對 |
| <https://developer.apple.com/forums/thread/756701> 原討論串內容 | 公開搜尋索引未收錄該 thread ID（技術事實已改由 Apple 官方文件確認） | 使用瀏覽器登入 Apple Developer Forums 直接檢視該 URL |
| 切換聊天室瞬間「記憶體解壓 vs. 加密 SQLite 查詢 vs. QML Delegate 重建」三者的精確耗時佔比 | 本次未對執行中 `PID 704` 進行動態採樣或 Instruments 剖析 | 在切換卡頓發生當下執行唯讀的 `sample 704 5` 或使用 Xcode Instruments（Time Profiler / System Trace）錄製切換瞬間呼叫堆疊 |
