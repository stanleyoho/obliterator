# LINE for Mac 切換聊天室卡頓研究報告

> 研究日期：2026-12-01（本機程序與系統資源快照取樣時間：11:43 CST）  
> 目標環境：macOS 27.0.1（Build `26A434`）、Mac14,9（Apple M2 Pro, `arm64`）、16 GiB RAM（`17179869184` bytes）、LINE for Mac `26.6.0`（Build `4004`, Universal `x86_64` + `arm64`, Bundle ID `jp.naver.line.mac`）  
> 研究對象：評估 LINE 切換聊天室卡頓成因，以及 **Obliterator**（非沙盒、只移到垃圾桶、可還原）是否能安全介入協助。

---

## 結論

1. **切換聊天室卡頓的成因尚未完成動態剖析，目前最高可能性的「待驗證假說（推論）」是長時間運行下的高記憶體壓縮／換頁，而非單純磁碟快取太大**：
   - 於 `2026-12-01 11:43` 取樣之本機快照顯示，LINE 主程序（`PID 704`）已連續運行 **4 天 13 小時以上**（`04-13:38:09`），佔用 `1422M` 記憶體，取樣當下其中 **`1398M`（約 98.3%）處於 macOS 壓縮狀態**（`CMPRS`），未壓縮 RSS 僅剩 `41104 KB`（約 40 MB），啟動以來累計 `FAULTS 39022542`、`PAGEINS 409059`；同時整機 16 GiB RAM 已使用 `15G`、僅餘 `128M` 未使用，壓縮器佔 `5308M`。上述數值為該時刻之快照，會隨操作與系統狀態動態變動。
   - 因取樣當下 LINE 處於 `sleeping` 且 `FAULTS` / `PAGEINS` / `swapins` 為累計值，**無法直接證明每次切換聊天室必發生 page-in**，故將其列為「待驗證假說（推論）」，其餘如加密 SQLite（`wxSQLite`）查詢延遲、QtWidgets＋QtQuick 混合介面重建與磁碟快取負載亦屬靜態架構佐證之**推論**。
2. **LINE 資料與快取皆位於受系統保護的沙盒容器內，外部讀取受阻且直接刪檔風險極高**：
   - 本機 `codesign` 確認 LINE 啟用了 `app-sandbox` 與 App Group `VUTU7AKEUR.jp.naver.line.mac`。macOS 14 Sonoma 起讀取其他 App 的 Data Container 受 TCC（`SystemPolicyAppData`）攔截；macOS 15 Sequoia 起 App Group Containers 受 SIP 保護。本機無授權環境下用 `ls`、`du` 讀取兩者皆回傳 `Operation not permitted`。
   - **未驗證邊界**：因 TCC 阻擋讀取，本機 LINE 容器內部實際子目錄結構、檔案大小與外部刪檔後果皆為**未驗證**；僅可從 `LINE` 二進位內的 `Data/Cache/` 字串**推論**程式內部有快取子目錄，且由官方說明確認只有「App 內建清除快取」保證不刪文字對話，但**已過伺服器保存期限的照片與影片清除後即無法再開啟**。
3. **對 Obliterator 的總體建議**：
   - **不做「外部刪除或搬移 LINE 容器內快取」**：與運行中資料庫競態、外部刪除後果未驗證、且在 TCC/SIP 邊界下無法保證 Obliterator「移到垃圾桶、可安全還原」的承諾。
   - **唯讀「App 容器容量盤點＋引導使用 LINE 內建清理」屬有條件的候選項目（授權與實測尚有不確定性）**：依 Apple DTS 於論壇說明，該類權限屬 `Transient, process lifetime`（推論理論上單次執行期授權不強制要求穩定簽章，跨重建保留 Full Disk Access 才需穩定簽章）；**然而開發者實務回報顯示 Sonoma+ 可能每次存取皆重複彈窗或直接以權限錯誤失敗，且透過 `NSOpenPanel` 選取上層資料夾後能否遞迴讀取受保護子目錄亦屬「未驗證」**，因此「不需穩定簽章即可完成唯讀盤點」仍為**推論／未驗證**。此外若盤點過程中部分目錄遭拒讀，總容量必須標示為「**不完整**」。
   - **使用者現在不用寫程式就能做的事（效果屬推論，待實測驗證）**：嘗試結束重開 LINE 觀察是否改善、關閉建議貼圖／自動播放以減少查詢與解碼（推論）、**先另存仍能開啟且須保留的照片與影片後**再執行 LINE 內建「設定 → 資料 → 快取資料 → 刪除」，並視磁碟空間（本機 Data 卷使用率 `94%`、僅餘 `27Gi`）與整機記憶體佔用釋放資源。

---

## 卡頓原因

> 說明：本次研究依規範未對運行中的 `PID 704` 進行動態剖析（`sample` / Instruments），下列排序與因果機制除明確標示之實測數值與官方文件外，均屬**推論**或**待驗證假說**。

### 1. 長時間未重啟伴隨高比例記憶體壓縮／系統高 Swap（可能性：高〔待驗證假說〕｜可信度：中，僅靜態快照，缺動態量測）

- **實測證據**（取樣時間：`2026-12-01 11:43 CST`）：
  本機 `sysctl`、`ps`、`top -l 1`、`vm_stat` 與 `df -h .` 實測輸出如下：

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

$ df -h .
Filesystem      Size    Used   Avail Capacity iused ifree %iused  Mounted on
/dev/disk3s5   460Gi   385Gi    27Gi    94%    7.2M  284M    2%   /System/Volumes/Data
```

- **待驗證假說（推論）**：於 `11:43` 取樣時，LINE 已連續運行 4.5 天以上，佔用 `1422M` 記憶體（`PURG 0B`），其中 `1398M`（98.3%）處於壓縮區、實體常駐 RSS 僅 `41104 KB`（約 40 MB），且整機 16 GiB RAM 僅剩 `128M` 未使用。**注意**：上述數值只是該時間點的快照（會隨後續使用變動，例如活躍使用後頁面解壓回升、RSS 增加而 `CMPRS` 下降）；且取樣當下 LINE 狀態為 `sleeping`，`FAULTS`（`39022542`）、`PAGEINS`（`409059`）與系統 `swapins`/`swapouts` 均為啟動以來**累計值**，**不能直接證明切換聊天室瞬間必然發生 page-in，亦無法推算單次切換等待秒數**。
- **驗證方法（分開判讀）**：
  1. 實際記錄從點擊聊天室到畫面就緒的**體感／碼表切換延遲（秒數）**；
  2. 同時於「閒置不操作」與「切換多個聊天室期間」各執行 `top -l 2 -pid <pid> -stats pid,mem,cmprs,faults,pageins` 觀察兩幀差值；
  3. **分開判讀限制**：`CMPRS` 下降可能單純代表被壓縮的頁面獲解壓縮回到 RSS，`FAULTS` 也包含不需讀取磁碟的 soft page fault，且全系統的 `swapins`/`swapouts` 計數**無法單獨歸因給 LINE**，須將延遲實測與進程計數分開對照（進一步定位須用 `sample <pid> 5` 或 Instruments）。

### 2. 加密 SQLite 資料庫查詢、碎片化或 WAL 膨脹（可能性：中｜可信度：低～中，推論且缺本機 DB 實測）

- **實證證據**：
  - 本機 `/Applications/LINE.app/Contents/PlugIns/sqldrivers/libqsqlite.dylib`（`3,322,944` bytes）與 `/Applications/LINE.app/Contents/Resources/opensource_notice.txt` 顯示 LINE 桌面版使用加密版 SQLite（`SQLite3-Encryption (WXwindows)` / `wxSQLite`）。**註**：`opensource_notice.txt` 第 1119 行標註的版本號為 `26.4.1`（`OSSNotice-LINE-Client_line-qt-desktop (Mac)_26.4.1_260820`），而非本機安裝的 `26.6.0`（推論 `26.6.0` 沿用該授權文件）。

```text
$ grep -iE 'sqlite|qt-6' /Applications/LINE.app/Contents/Resources/opensource_notice.txt | head -n 10
SQLite3-Encryption (WXwindows)
https://github.com/darkman66/SQLite3-Encryption
https://doc.qt.io/qt-6/licenses-used-in-qt.html#qt-core
https://doc.qt.io/qt-6/licenses-used-in-qt.html#qt-5-core-compatibility-apis
https://doc.qt.io/qt-6/licenses-used-in-qt.html#qt-gui
https://doc.qt.io/qt-6/licenses-used-in-qt.html#qt-network
https://doc.qt.io/qt-6/licenses-used-in-qt.html#qt-svg
https://doc.qt.io/qt-6/licenses-used-in-qt.html#qt-shader-tools
https://doc.qt.io/qt-6/licenses-used-in-qt.html#qt-qml
https://doc.qt.io/qt-6/licenses-used-in-qt.html#qt-quick

$ grep -nE 'wxSQLite|SQLite3-Encryption|OSSNotice' /Applications/LINE.app/Contents/Resources/opensource_notice.txt
10:SQLite3-Encryption (WXwindows)
11:https://github.com/darkman66/SQLite3-Encryption
805:SQLite3-Encryption NOTICE
819:wxSQLite
1119:(OSSNotice-LINE-Client_line-qt-desktop (Mac)_26.4.1_260820)

$ strings /Applications/LINE.app/Contents/MacOS/LINE | grep -E 'sqlite_crypt|PRAGMA vacuum' | sort -u
PRAGMA vacuum_db.synchronous=OFF
SELECT pw=sqlite_crypt(?1,pw), isAdmin FROM "%w".sqlite_user WHERE uname=?2
sqlite_crypt
```

  - SQLite 官方文件指出長期寫入碎片化與未合併之 WAL 對查詢的影響：
    - [SQLite VACUUM 官方文件](https://www.sqlite.org/lang_vacuum.html)：`"Frequent inserts, updates, and deletes can cause the database file to become fragmented — where data for a single table or index is scattered around the database file. Running VACUUM ensures that each table and index is largely stored contiguously within the database file."`
    - [SQLite WAL 官方文件](https://www.sqlite.org/wal.html)：`"On the other hand, read performance deteriorates as the WAL file grows in size since each reader must check the WAL file for the content and the time needed to check the WAL file is proportional to the size of the WAL file."`
- **推論**：切換聊天室須查詢近期訊息、未讀計數與聯絡人／群組資料；若本機加密 SQLite 檔案經長期使用產生碎片化或 WAL 累積，加上逐頁加解密負擔，可能增加查詢延遲。**未驗證部分**：因 TCC 阻擋存取容器，本機資料庫實際檔案數量、檔案大小與是否開啟 WAL 皆「未驗證」，亦無動態 SQLite 查詢耗時 profiling。

### 3. Qt 6.6.3 混合架構（QtWidgets 聊天列表＋QML 視窗／元件與動畫函式庫）介面重建（可能性：中｜可信度：低～中，推論）

- **實證證據**：
  - 本機 `otool -L` 與 `ls` 顯示 `LINE`（`6.6.3`）同時動態連結 **QtWidgets**（`QtWidgets.framework`、`QtQuickWidgets.framework`、`QtMultimediaWidgets.framework`）與 **QtQuick / QtQml**（`QtQuick.framework`、`QtQml.framework`、`QtQuickControls2.framework`）及 `libskottie.1.dylib`（約 `33 MiB`）：

```text
$ ls /Applications/LINE.app/Contents/Frameworks | grep -E 'QtQuick|QtQml|QtWidgets|skottie'
libskottie.1.dylib
QtQml.framework
QtQmlModels.framework
QtQmlWorkerScript.framework
QtQuick.framework
QtQuickControls2.framework
QtQuickControls2Basic.framework
QtQuickControls2BasicStyleImpl.framework
QtQuickControls2Fusion.framework
QtQuickControls2FusionStyleImpl.framework
QtQuickControls2Impl.framework
QtQuickDialogs2.framework
QtQuickDialogs2QuickImpl.framework
QtQuickDialogs2Utils.framework
QtQuickLayouts.framework
QtQuickShapes.framework
QtQuickTemplates2.framework
QtQuickWidgets.framework
QtWidgets.framework

$ otool -L /Applications/LINE.app/Contents/MacOS/LINE | grep -iE 'Qt|skottie' | head -n 20
	@rpath/libskottie.1.dylib (compatibility version 1.0.0, current version 1.0.0)
	@rpath/QtCore5Compat.framework/Versions/A/QtCore5Compat (compatibility version 6.0.0, current version 6.6.3)
	@rpath/QtLabsQmlModels.framework/Versions/A/QtLabsQmlModels (compatibility version 6.0.0, current version 6.6.3)
	@rpath/QtMultimediaQuick.framework/Versions/A/QtMultimediaQuick (compatibility version 6.0.0, current version 6.6.3)
	@rpath/QtMultimediaWidgets.framework/Versions/A/QtMultimediaWidgets (compatibility version 6.0.0, current version 6.6.3)
	@rpath/QtQuickControls2.framework/Versions/A/QtQuickControls2 (compatibility version 6.0.0, current version 6.6.3)
	@rpath/QtQuickWidgets.framework/Versions/A/QtQuickWidgets (compatibility version 6.0.0, current version 6.6.3)
	@rpath/QtQuick.framework/Versions/A/QtQuick (compatibility version 6.0.0, current version 6.6.3)
	@rpath/QtQmlModels.framework/Versions/A/QtQmlModels (compatibility version 6.0.0, current version 6.6.3)
	@rpath/QtQml.framework/Versions/A/QtQml (compatibility version 6.0.0, current version 6.6.3)
	@rpath/QtOpenGL.framework/Versions/A/QtOpenGL (compatibility version 6.0.0, current version 6.6.3)
	@rpath/QtSvg.framework/Versions/A/QtSvg (compatibility version 6.0.0, current version 6.6.3)
	@rpath/QtTextToSpeech.framework/Versions/A/QtTextToSpeech (compatibility version 6.0.0, current version 6.6.3)
	@rpath/QtMultimedia.framework/Versions/A/QtMultimedia (compatibility version 6.0.0, current version 6.6.3)
	@rpath/QtNetwork.framework/Versions/A/QtNetwork (compatibility version 6.0.0, current version 6.6.3)
	@rpath/QtWidgets.framework/Versions/A/QtWidgets (compatibility version 6.0.0, current version 6.6.3)
	@rpath/QtGui.framework/Versions/A/QtGui (compatibility version 6.0.0, current version 6.6.3)
	@rpath/QtCore.framework/Versions/A/QtCore (compatibility version 6.0.0, current version 6.6.3)

$ strings /Applications/LINE.app/Contents/MacOS/LINE | grep -oE 'Chat(Recv|Send)[A-Za-z]*DelegateWidget' | sort -u | wc -l
      56

$ strings /Applications/LINE.app/Contents/MacOS/LINE | grep -c QAbstractItemView
10
```

  - 二進位字串另顯示 `QAbstractItemView::ScrollHint`（`onChatScrollTo( QString, QAbstractItemView::ScrollHint )`）、`QQuickWidget::Status` 與 56 種 `Chat(Recv|Send)...DelegateWidget`（如 `ChatRecvStickerDelegateWidget`、`ChatRecvFlexCarouselDelegateWidget`、`ChatRecvMultipleImageDelegateWidget` 等）。
- **推論**：LINE 的聊天訊息列表底層是 **QtWidgets item view（`QAbstractItemView` + 56 種 `DelegateWidget`）與 `QQuickWidget`／QtQuick 視窗並存的 Qt 混合架構**，並非純 QML `ListView`。切換聊天室時，`ChatMessageView` 須重建或重繪多種類型的 `DelegateWidget`、載入圖片與動畫元件（如 `libskottie` Lottie 動畫）並更新視圖捲動位置，在含大量多媒體或 Flex 卡片的聊天室可能對 UI 主執行緒造成短時尖峰；此推測尚缺切換當下 CPU profile 實證，可信度為「低～中」。

### 4. 磁碟快取累積與背景貼圖聯想／媒體預覽負載（可能性：中｜可信度：中，推論）

- **實證證據**：
  - LINE 官方支援中心（[help.line.me](https://help.line.me/line/?contentId=20005079)）明載：
    > `"When you use LINE regularly, cached data and chat history data start to build up, which can cause the app to run slowly."`
  - 本機 `LINE` 二進位字串顯示具有獨立的自動建議貼圖資料庫與設定鍵（`[DB] auto-suggest path, %s`、`desktop.settingchats.desc.autosuggeststickers`）、GIF 自動播放（`desktop.settingchats.desc.autoplaygifs`）及快取路徑字串 `Data/Cache/`；且 `LINE.SeekPreviewService.xpc`（PID `56228`）與 `LINE.MediaService.xpc`（PID `56229`）持續於背景運行超過 20 小時。
- **推論**：切換聊天室若觸發大量縮圖／媒體快取讀取、預覽服務喚醒或初始化建議貼圖本地查詢，可能加劇短暫卡頓。（*因 TCC 阻擋，本機快取目錄實際檔案數與容量皆為「未驗證」。*）

### 5. Rosetta 2 架構轉譯疑慮（可能性：低｜可信度：低，未驗證）

- **實證證據**：`uname -m` 回傳 `arm64`，`file /Applications/LINE.app/Contents/MacOS/LINE` 確認為含 `x86_64` 與 `arm64` 的 Universal binary：

```text
$ file /Applications/LINE.app/Contents/MacOS/LINE
/Applications/LINE.app/Contents/MacOS/LINE: Mach-O universal binary with 2 architectures: [x86_64:Mach-O 64-bit executable x86_64] [arm64]
```

- **推論與未驗證**：macOS 在 Apple Silicon 上對 Universal binary 預設以原生 `arm64` 執行，但因本次未檢查系統「活動監視器」的「種類（Kind）」欄或 `sysctl.proc_translated` 以實證 `PID 704` 當下確實以 `Apple`（而非強制開啟 Rosetta 的 `Intel`）運行，故標為**未驗證**（見 `## 未驗證清單`）。

---

## 資料夾表

> **重要限制說明**：本機實測讀取 `~/Library/Containers/jp.naver.line.mac/Data` 與 `~/Library/Group Containers/VUTU7AKEUR.jp.naver.line.mac` 皆遭系統 TCC 拒絕（`Operation not permitted`）。因此**本機容器內部各子資料夾的實際路徑名稱、檔案清單與容量皆屬「未驗證」**，下表僅依據沙盒與 Entitlements 實測、二進位關鍵字串及 LINE 官方說明保守區分。

| 路徑／項目 | 性質與來源依據 | 可否安全重建 | 刪除後果（對話遺失／需重登） |
| --- | --- | --- | --- |
| `~/Library/Containers/jp.naver.line.mac/Data/` | LINE 沙盒容器根目錄（本機 `codesign` 確認 `app-sandbox = true`；實際內部目錄結構**未驗證**） | **不可整包刪除** | **推論／未驗證**：容器內同時存放本機資料與設定；依 [LINE Help](https://help.line.me/line/ios/categoryId/20000138/pc?lang=en) 清除電腦端聊天紀錄不可復原（`"Deleted chat histories cannot be restored."`）。至於是否一定導致重登，因 `codesign` 亦顯示 LINE 宣告了 `keychain-access-groups: ["VUTU7AKEUR.jp.naver.line.mac"]`，部分憑證可能存於 Keychain，故單刪容器對登入工作階段的確切影響標為**推論／未驗證** |
| 容器內加密資料庫（推測路徑與檔案名如 `.edb` / `-wal` / `-shm` 屬**未驗證**） | 本機確認 `libqsqlite.dylib` 與 `opensource_notice.txt`（`SQLite3-Encryption` / `wxSQLite`）及二進位字串 `sqlite_crypt`、`[AUTH] validate storage integrity!`，**推論**本機聊天資料存於加密 SQLite 檔 | **不可重建**（伺服器不保證永久保留全部歷史） | **推論**：刪除將遺失未同步或僅存本機的對話紀錄，且可能觸發 `[AUTH] storage integrity error occurs` 導致帳號狀態異常或需重登 |
| 容器內快取目錄（本機 `LINE` 二進位出現 `Data/Cache/` 與 `[CacheMigrationManager]`；實機確切完整路徑**未驗證**） | 暫存圖片、縮圖、媒體或相簿快取（二進位字串 `Data/Cache/`、`[ImageCacheStorage]`、`[VideoCacheManager]`、`[CacheMigrationManager] resetAlbumCache`） | **有條件可重建（僅限透過 LINE 內建清除）**：文字對話與尚未過期的媒體可重建；**但超過 LINE 伺服器保存期限的照片與影片清除後即無法再開啟**（見下方官方原文）；外部直接刪除之安全性**未驗證** | **官方明確聲明僅限 LINE App 內建清除**（[help.line.me/?contentId=20005079](https://help.line.me/line/?contentId=20005079&lang=en)）：`"- Deleting your cached data will not delete other data, such as your chat history."` 且 `"You will not be able to view data such as photos or videos after their storage period has passed."`。**從外部手動刪除 `Cache` 目錄的後果標為「未驗證」** |
| 容器內設定、自動建議資料庫與貼圖資產（二進位字串 `/Sticker`、`[DB] auto-suggest path`；實機路徑**未驗證**） | 偏好設定、建議貼圖索引與貼圖快取 | 貼圖資產原則上可重下（**推論**）；設定／認證資料不可隨意刪除 | 實際子目錄與刪除後影響皆屬**未驗證** |
| `~/Library/Group Containers/VUTU7AKEUR.jp.naver.line.mac/` + Keychain Access Group | 本機 `codesign -d --entitlements - /Applications/LINE.app` 與 `ShareExt.appex` 確認共用 `VUTU7AKEUR.jp.naver.line.mac` 群組與同名 Keychain group；內部檔案**未驗證** | **不可外部刪除** | 實際內容與刪除影響皆屬**未驗證**（因 macOS 15+ SIP 與 TCC 阻擋讀取） |
| `/Applications/LINE.app` | 應用程式本體（Qt 6.6.3、`libskottie`、`LineCall.app`、6 個 `XPCServices`） | 重新安裝即可重建 | 只讀程式檔，不含使用者聊天紀錄（本機 `ls -la /Applications/LINE.app/Contents` 確認） |

---

## LINE 內建清理

結合 LINE 官方支援中心說明與本機 `LINE` 26.6.0 二進位 `tab_data` 字串反查，需要注意兩點：
- **官方文件兩種路徑寫法**：LINE Help 網頁中對手機版（iOS/Android）記載為 **Settings → Chats → Delete data → Cache → Clear**，而對桌面版（PC/Mac）則記載為 **Settings → Data → Cached data → Delete**（見下方引文）；本機 26.6.0 實際繁體中文介面按鈕文字因未操作 App 實機介面而列於 `## 未驗證清單`，以實機畫面為準。
- **本機二進位 `tab_data` 顯示三個清理動作鍵**：`btClearCachedData`、`btClearAlbumCachedData`、`btClearLocalChatHistory`。

1. **快取資料（`btClearCachedData`）— 安全（須先備份過期媒體）**
   - **官方步驟（PC/Mac）**：[help.line.me/line/?contentId=20005079](https://help.line.me/line/?contentId=20005079&lang=en) 與 [categoryId/20000139/pc?lang=en](https://help.line.me/line/ios/categoryId/20000139/pc?lang=en)：
     > `"- Deleting your cached data will not delete other data, such as your chat history."`
     > `"You will not be able to view data such as photos or videos after their storage period has passed."`
     > `"1. Click Settings icon at the bottom of the main menu > Settings. 2. Click Data. 3. Under \"Cached data\", tap Delete."`
   - **會刪什麼**：暫存圖片、檔案與快取片段；**不會刪除文字聊天記錄**。
   - **注意事項**：超過伺服器保存期限的照片／影片／檔案清除本機快取後將無法再次檢視，建議先另存仍能開啟且需要保留的媒體。

2. **相簿快取（`btClearAlbumCachedData`）— 獨立按鈕（26.6.0 實機表現未驗證）**
   - **依據**：本機 `LINE` 二進位在 `tab_data` 並列有 `btClearAlbumCachedData` 與 `settings.deletedata.menu.albumcache`、`settings.deletedata.desc.clearalbumcache`、`settings.data.desc.clearallalbumcache`。
   - **推論與未驗證**：程式內部將相簿快取獨立於一般聊天快取處理，推論清除後僅移除本機相簿預覽快取；實際 UI 文案與可釋放容量標「未驗證」。

3. **聊天記錄（`btClearLocalChatHistory`）— 危險、切勿誤按**
   - **官方步驟與警告**：[help.line.me/line/ios/categoryId/20000138/pc?lang=en](https://help.line.me/line/ios/categoryId/20000138/pc?lang=en)：
     > `"1. Click Settings icon at the bottom of the main menu > Settings. 2. Click Data. 3. Under \"Chat history\", click Delete."`
     > `"Deleted chat histories cannot be restored."`
   - **會刪什麼**：不可逆地刪除本機聊天記錄。

---

## 存取限制

### 1. macOS TCC 保護其他 App 的 Data Container（macOS 14 Sonoma 起）

- 自 macOS Sonoma（14）起，系統透過 TCC（`kTCCServiceSystemPolicyAppData` / MDM 服務鍵 `SystemPolicyAppData`）保護其他 App 的沙盒 Data Container：
  - [Apple Developer: PrivacyPreferencesPolicyControl.Services](https://developer.apple.com/documentation/devicemanagement/privacypreferencespolicycontrol/services)：`"Specifies the policies for the app to access the data of other apps."`
  - [Apple Developer: NSAppDataUsageDescription](https://developer.apple.com/documentation/bundleresources/information-property-list/nsappdatausagedescription)：`"A message that tells people why the app needs to access files in other apps' sandbox containers."`
  - [WWDC23 Session 10053 — What's new in privacy](https://developer.apple.com/videos/play/wwdc2023/10053/)：未獲權限的第三方程序存取其他 App 資料容器時會於存取當下請求使用者同意；而已有完全取用磁碟權限的工具不會再逐次彈窗：
    > `"For backup utilities or disk-management tools that have already been granted Full Disk Access, no additional prompt will be shown at time of access, since people have already chosen to allow these apps access to all files."`
  - **授權時效與實務反例（Apple Developer Forums）**：
    - Apple DTS 於 [Apple Developer Forums Thread 742147](https://developer.apple.com/forums/thread/742147) 說明 TCC 權限分為三種持久層級，此類跨 App 容器存取屬於 **`Transient, process lifetime`**：
      > `"TCC privileges fall into various groups, including: Persistent, system wide. Persistent, per user. Transient, process lifetime."`
    - 然而**同一討論串中的開發者實務回報顯示**（該串標題：`"macOS keeps showing \"[App] would like to access data from other apps\" warning even if accepting it each time"`），在掃描其他 App 容器時即使每次點擊同意，仍可能於存取不同目錄／後續存取時反覆出現 `"\"[App Name]\" would like to access data from other apps. Keeping app data separate makes it easier to manage your privacy and security."` 提示；另有相關討論指出在 Sonoma 上有時不會跳出同意視窗，而是直接以權限錯誤失敗（參見審查提及之 <https://developer.apple.com/forums/thread/739602> 一帶討論，本環境公開索引未直接檢出該串全文，標「未驗證」）。
  - [The Eclectic Light Company (Howard Oakley)](https://eclecticlight.co/2025/03/12/why-all-this-privacy-protection-an-overview/) 亦說明了傳統 POSIX 權限／ACL 無法區隔同一使用者下不同 App 的私密資料。

### 2. macOS 15 Sequoia 起 Group Containers 受 SIP 保護

- 依 [Apple Developer: Accessing app group containers in your existing macOS app](https://developer.apple.com/documentation/security/accessing_app_group_containers_in_your_existing_macos_app)：
  > `"In macOS 15 and later, app group containers offer System Integrity Protection for your app's local files even if the app doesn't have the App Sandbox capability. These app group containers limit access by apps that aren't in the app group."`
- 另可參考 [Protecting local app data using containers on macOS](https://developer.apple.com/documentation/security/protecting-local-app-data-using-containers-on-macos) 與 [Michael Tsai: Group Container Names in Sequoia](https://mjtsai.com/blog/2024/09/11/group-container-names-in-sequoia/)。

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

檢視本專案現況（[build-app.sh](../../build-app.sh)、[cleaner.py](../../cleaner.py)、[app_engine.py](../../app_engine.py) 與 [Info.plist](../../dist/Obliterator.app/Contents/Info.plist)）：
- `dist/Obliterator.app` 目前為 **非沙盒** 且採用 **ad-hoc 簽章**（`codesign --force --sign -`），`Info.plist` 僅宣告桌面／文件／下載／外接磁碟權限說明，沒有 `NSAppDataUsageDescription`；`cleaner.py` 的 `SYSTEM` 清單將 `~/Library` 列為系統保護路徑。
- 於實作 worktree 根目錄執行本機檢查 `Obliterator.app` 簽章指定需求（designated requirement）如下：

```text
$ codesign -d -r- dist/Obliterator.app 2>&1
Executable=/Users/<user>/<workspace>/dist/Obliterator.app/Contents/MacOS/FileCleaner
# designated => cdhash H"6457533b5d7901c9b0fd5b931f0099acf99cdb63"
```

將 Obliterator 讀取或盤點 App 容器的前提依授權途徑拆開說明：

1. **(a) macOS 14 Sonoma 起執行期存取提示（App Data）— 推論／未驗證**：
   - 依 Apple DTS（[thread 742147](https://developer.apple.com/forums/thread/742147)），App Data 授權屬於 `Transient, process lifetime`。理論上這表示單次工作階段不須穩定簽章或 Full Disk Access 即可於該行程生命週期內唯讀（可在 `Info.plist` 加入 `NSAppDataUsageDescription`）。
   - **但此途徑之實際可用性標為「推論／未驗證」**：因 [thread 742147](https://developer.apple.com/forums/thread/742147) 同串已有開發者回報每次存取仍重複彈窗，且 Sonoma 上有時會不跳提示直接失敗，加上目前未以 ad-hoc 簽章的 `dist/Obliterator.app` 實測讀取他 App 容器（是否會跳出提示、同意後能維持多久均未測），**不能斷言「不需穩定簽章即可順利完成唯讀盤點」**。
2. **(b) 使用者透過 `NSOpenPanel` 主動選取資料夾 — 未驗證**：
   - 由使用者在檔案選擇器自行指定目標目錄（`app/ContentView.swift` 目前即採用 `NSOpenPanel`）。但選取上層資料夾後能否遞迴讀到受 TCC/SIP 保護的子目錄並未於 `Obliterator.app` 實測（標「**未驗證**」）；且一旦盤點過程中遇到部分子目錄被拒讀（`Operation not permitted`），顯示的容量總量**必須明確標記為「不完整」**。
3. **(c) 若要跨版本／跨重建保留「完全取用磁碟權限」（Full Disk Access），才需要穩定簽章**：
   - [eclecticlight.co (2018-10-02)](https://eclecticlight.co/2018/10/02/how-privacy-protection-is-enforced-through-the-attribution-chain/) 指出 ad-hoc 簽章本機亦可手動授予 TCC/FDA（該篇原文於本環境僅取得搜尋摘要，逐字核對列於未驗證清單）。但實測 `codesign -d -r- dist/Obliterator.app` 顯示其 designated requirement 直接綁定當前二進位 `cdhash`；因此**推論**每次 `./build-app.sh` 重建改變 `cdhash` 後，先前手動授予的 TCC/FDA 權限會失效或須重新授權。唯有希望跨重建長期保留 FDA 免重設時，才需要改用穩定簽章憑證。
4. **若涉及「移到垃圾桶＋還原」的額外阻礙**：即使取得讀取權限，將運行中 App 的容器檔案移至 `~/.Trash` 仍有與 LINE 競態損毀資料的風險，且事後還原寫回受 TCC/SIP 保護的容器路徑也可能被阻擋或與 LINE 新建檔案衝突。

---

## 基線查證

逐條查證主線基線（`spec.md`「已知資料」共 6 項）：

1. **本機進程、記憶體與 Framework 基線**：**確認（靜態項目）＋ 更正（即時變動數值）**
   - 基線稱：`ps -p 704` → ELAPSED `04-13:12:53`；`top -l 1 -pid 704` → MEM `1433M`、#TH 47；`sysctl hw.memsize` → 16 GB；`LINE.app/Contents/Frameworks` 含 QtQuick、QtQml。
   - **確認**：PID 仍為 `704`、`sysctl hw.memsize` 為 `17179869184`（16 GiB）、`ls /Applications/LINE.app/Contents/Frameworks | grep -E 'QtQuick|QtQml|QtWidgets|skottie'` 與 `otool -L /Applications/LINE.app/Contents/MacOS/LINE` 確認含 `QtQuick.framework`、`QtQml.framework`（Qt `6.6.3`）與 `QtWidgets.framework`、`libskottie.1.dylib`。
   - **更正（即時數值變動，於 `2026-12-01 11:43` 取樣）**：`ELAPSED` 由 `04-13:12:53` 變為 `04-13:38:09`；`MEM` 由 `1433M` 變為 `1422M`（其中 `CMPRS 1398M`）；`#TH` 由 `47` 變為 `31`。以上皆為該取樣時刻之即時值，會隨時間與使用狀態變動。

2. **官方 LINE 清除快取說明（`contentId=20005079`）**：**確認**
   - 基線稱：官方 <https://help.line.me/line?contentId=20005079> 「Clearing cached data to make LINE run faster」：Settings → Data → Cached data → Delete；「will not delete other data, such as your chat history」。
   - 查證結果：透過搜尋取得 [help.line.me/line/?contentId=20005079](https://help.line.me/line/?contentId=20005079&lang=en) 與 [categoryId/20000139/pc?lang=en](https://help.line.me/line/ios/categoryId/20000139/pc?lang=en) 原文：`"Deleting your cached data will not delete other data, such as your chat history."`、`"You will not be able to view data such as photos or videos after their storage period has passed."` 與 `Settings > Data > Cached data > Delete`（註：官方文件另有手機版 `Settings → Chats` 路徑寫法；本機二進位另顯示 `btClearAlbumCachedData` 與 `btClearLocalChatHistory`）。

3. **opticlear.app 文章與「無獨立快取資料夾」說法**：**未驗證（原網頁全文未能取得），「有快取子目錄」僅為推論**
   - **基線轉述的廠商說法（未驗證）**：基線指 `opticlear.app` 稱 LINE 沒有獨立快取資料夾、快取與聊天資料混放，並引用 `"Don't delete the whole data folder"`。主線提供其實際網址為 <https://opticlear.vercel.app/uninstall-line-mac/>（索引頁 <https://opticlear.app/guides>），但本環境的搜尋工具（`search_web`，且 shell 無網路）未能檢索到該頁原文或 `"Don't delete the whole data folder"` 原句，故**廠商原文與該篇所列之歷史路徑皆標為「未驗證」**。
   - **本機二進位線索（推論）**：本機 `LINE` 二進位含有 `Data/Cache/` 字串、`[CacheMigrationManager]` 及分別的 `btClearCachedData`／`btClearAlbumCachedData` 按鈕鍵，由此**推論** LINE 內部應有 `Data/Cache/` 等快取子目錄，而非完全沒有區分快取路徑。
   - **本機未確認路徑（未驗證）**：本機 `~/Library/Containers/jp.naver.line.mac/Data` 遭 TCC 阻擋讀取，容器內實際子目錄名稱與位置**未驗證**；惟因所有資料均位於同一沙盒容器內，「不要整包刪除 Data 容器」的風險方向與本機 entitlements（`app-sandbox = true`）及 [LINE Help](https://help.line.me/line/ios/categoryId/20000138/pc?lang=en) 警告一致。

4. **本機讀取 LINE 容器權限受阻**：**確認**
   - 基線稱：`~/Library/Containers/jp.naver.line.mac/Data` 與 `~/Library/Group Containers/VUTU7AKEUR.jp.naver.line.mac` 用 `ls`、`du` 讀取 → `Operation not permitted`。
   - 查證結果：本機實測 `ls -la` 與 `du -sh` 均原樣輸出 `Operation not permitted`（見「存取限制」輸出區塊）。

5. **WWDC23 Session 10053 與 macOS Sequoia Group Containers SIP 保護**：**確認（並補充 Apple 官方來源與論壇實務反例）**
   - 基線稱：WWDC23 session 10053 指 Sonoma 起存取其他 App data container 會要求同意，已有完全取用磁碟權限的工具不會再跳提示；Sequoia 起 Group Containers 受 SIP 保護（引自 `developer.apple.com/forums/thread/756701`）。
   - 查證結果：
     - WWDC23 Session 10053（[developer.apple.com/videos/play/wwdc2023/10053/](https://developer.apple.com/videos/play/wwdc2023/10053/)）**確認**：`"For backup utilities or disk-management tools that have already been granted Full Disk Access, no additional prompt will be shown at time of access, since people have already chosen to allow these apps access to all files."` 並補充 [thread 742147](https://developer.apple.com/forums/thread/742147) 之 Apple DTS 原文（`Transient, process lifetime`）與實務反覆彈窗回報。
     - Sequoia Group Containers 受 SIP 保護之技術事實**確認**，原引用 `developer.apple.com/forums/thread/756701` 在公開搜尋索引中查無原文（該論壇連結標「未驗證」），已由 Apple 官方文件（[accessing_app_group_containers_in_your_existing_macos_app](https://developer.apple.com/documentation/security/accessing_app_group_containers_in_your_existing_macos_app)）直接**確認**：`"In macOS 15 and later, app group containers offer System Integrity Protection for your app's local files even if the app doesn't have the App Sandbox capability."`

6. **基線初步建議（不做 LINE 快取刪除，改做唯讀盤點並引導內建清理）**：**確認不做快取刪除；唯讀盤點之實際權限可行性標「推論／未驗證」**
   - 基線稱：不做「LINE 快取刪除」；改做唯讀的「App 容器容量盤點」，並引導使用者用 LINE 內建清除。
   - 查證結果：**確認**「不做 LINE 快取刪除」最符合 Obliterator「不損資料、可還原」的定位；至於唯讀盤點，目前僅能以 `Transient, process lifetime`（[thread 742147](https://developer.apple.com/forums/thread/742147)）或 `NSOpenPanel` **推論**單次讀取可能不需穩定簽章，但是否反覆彈窗、能否遞迴讀取受保護子目錄、以及 ad-hoc 簽章實測結果均為**未驗證**（跨重建保留 Full Disk Access 才確定需要穩定簽章）。

---

## 對 Obliterator 的建議

> 以下僅列建議與前提，不涉及程式碼或模組實作設計細節。

### 建議做什麼

1. **維持一般磁碟清理作為主軸（僅限於確認可用空間不足的情況，且須說明「移到垃圾桶不會回收空間」）**
   - 實測本機 `/System/Volumes/Data` 已用 `385Gi / 460Gi`（使用率 `94%`，僅餘 `27Gi`）。當確認磁碟空間不足時，Obliterator 現有針對一般目錄的大型檔案、舊安裝檔與重複檔清理可協助騰出空間（註：釋放磁碟空間僅解決空間不足，不代表能改善記憶體壓力）。
   - **重要機制提醒（依 [README.md](../../README.md) 第 26 行、第 38 行）**：Obliterator 將檔案移至 `~/.Trash` 本身**不會立即回收磁碟空間**（`APFS 共用區塊、硬連結與垃圾桶會影響實際可用空間`），必須由使用者手動**永久清空垃圾桶**才會實際釋放空間；而**一旦清空垃圾桶即無法透過 Obliterator 還原**（`清空垃圾桶前，可用該指令移回原路徑`）。
2. **將「唯讀 App 容器容量盤點＋LINE 內建清理引導」列為有條件的後續候選項目**
   - 若未來決定提供通訊軟體空間健檢，應僅止於**唯讀計算容器大小**（不深入修改內部檔案），並引導使用者回到 LINE 內建清除（提醒先另存仍可開啟之照片／影片，且切勿點「聊天記錄 → 刪除」）。
   - **前提條件**：須先實測確認 ad-hoc 簽章的 Obliterator 透過 `NSOpenPanel` 或 Sonoma+ App Data 執行期提示能否穩定遞迴讀取容器而不被反覆彈窗或直接拒讀；若希望跨重建長期保存「完全取用磁碟權限」，須把 ad-hoc 簽章改為穩定憑證；且當任何子目錄遭遇 `Operation not permitted` 時，盤點總容量**必須標記為「不完整」**，不可呈現為完整容量或 0 bytes。

### 建議不做什麼

1. **不做「從外部刪除／搬移 LINE 快取或容器檔案」**
   - LINE 容器內快取與加密資料庫（`wxSQLite`）共存於受保護沙盒內，外部直接刪檔缺乏官方清理契約且後果**未驗證**；將運行中容器檔案移入 `~/.Trash` 不僅可能與 LINE 併發競爭，事後還原回受 TCC/SIP 保護的容器路徑也極易受阻或覆蓋衝突。
2. **不放寬 `cleaner.py` 對 `~/Library` 的預設全域保護**
   - 維持一般掃描對 `~/Library` 的保護，避免誤將 App 資料庫、Keychain 或設定檔列為可搬移大型檔案。
3. **不對 LINE 執行自動強制結束或對加密資料庫執行外部 `VACUUM`**
   - 加密 SQLite 金鑰不明且外部強制寫入／殺行程有損毀資料之虞。

---

## 使用者現在可做

> 說明：以下第 1、2 項的效能改善幅度均為**推論**，請實際操作後觀察切換體感是否改善；官方文件對設定路徑有 `Settings → Chats`（行動版）與 `Settings → Data`（PC/Mac 版）兩種寫法，以下請以你本機 LINE 26.6.0 實機介面為準。

1. **嘗試完整結束並重開 LINE（推論，效果待實測驗證）**
   - 使用 `Cmd + Q`（或 LINE 選單退出）完整關閉已連跑 4.5 天的 LINE 後重開。
   - **推論**：重開會釋放該程序累積的 `1422M` 記憶體與壓縮頁佔用（於 `11:43` 取樣時曾達 98.3% 壓縮），可作為驗證「記憶體壓縮是否為主因」的第一步；實際改善程度待重開後實測。
2. **關閉消耗資源與觸發查詢的聊天設定（推論，介面名稱以實機為準）**
   - 進入 LINE 設定的聊天相關分頁，關閉「建議貼圖／自動推薦貼圖」（推論可減少每次切換與輸入時對 `auto-suggest` 本地 SQLite 資料庫的即時查詢）與「自動播放 GIF／影片」（推論可減少進入多媒體群組時 `MediaService.xpc` 與混合元件的即時解碼負載）。
3. **先備份過期風險媒體，再執行 LINE 內建清除快取（官方確認安全，不刪文字對話）**
   - **步驟前提醒**：依 [LINE Help](https://help.line.me/line/?contentId=20005079&lang=en) 官方警告（`"You will not be able to view data such as photos or videos after their storage period has passed."`），清理快取前請**先檢查並另存目前仍能開啟、且需要保留的照片、影片或檔案**。
   - 確認備份後，依官方指示前往「設定 → 資料 → 快取資料 → 刪除」（並可檢視同頁面相簿快取選項）。⚠️ **務必避開同頁面的「聊天記錄 → 刪除」**（官方明載刪除後無法復原）。
4. **檢查整機記憶體與磁碟剩餘空間**
   - 本機 16 GiB RAM 於 `11:43` 取樣時 `PhysMem: 15G used`、`128M unused`、系統卷使用率 `94%`（餘 `27Gi`）。適時關閉高記憶體佔用的閒置程式／瀏覽器分頁並維持合理 SSD 剩餘空間，可減少系統進入高壓縮與頻繁 swap 的機率（改善幅度屬**推論**）。

---

## 未驗證清單

| 未驗證項目 | 為何未驗證 | 驗證方法 |
| --- | --- | --- |
| ad-hoc 簽章的 `Obliterator.app` 讀取 `~/Library/Containers/<其他 App>/Data` 時會不會跳 App Data 提示、同意後維持多久，以及經 `NSOpenPanel` 選資料夾能否遞迴讀取受保護子目錄 | 規範不得對本機系統／權限與 LINE 進行改動或實作測試；且 Apple 論壇 742147 有反覆彈窗回報，739602 提及 Sonoma 可能不跳提示直接失敗 | 在測試用 App（**非 LINE**）容器或測試資料夾上，用 `dist/Obliterator.app` 執行一次唯讀盤點（以及一次透過 `NSOpenPanel` 選取），記錄提示次數、授權維持時間與實際成功／拒讀清單 |
| 切換聊天室當下是否真的觸發大量 page-in／解壓縮（或何者為真正瓶頸） | 本次 `11:43` 取樣時 LINE 為 `sleeping`，且 `FAULTS`/`PAGEINS`/`swapins` 皆為累計值；未執行動態 profiling | 記錄切換聊天室的實際延遲秒數，並於「閒置」與「切換期間」分開執行 `top -l 2 -pid <pid> -stats pid,mem,cmprs,faults,pageins` 觀察增量（不將系統 swap 單獨歸因給 LINE）；進一步剖析可使用 `sample <pid> 5` 或 Instruments |
| 本機 `~/Library/Containers/jp.naver.line.mac/Data` 與 `~/Library/Group Containers/VUTU7AKEUR.jp.naver.line.mac` 內實際子目錄（如 `Cache/`、`db/`）、檔案名與各自容量 | 執行環境無完全取用磁碟權限，遭 macOS TCC 阻擋（`Operation not permitted`） | 在 Finder 按 `Cmd + Shift + G` 開啟該路徑檢視，或於系統設定暫時授予終端機「完全取用磁碟」後執行唯讀 `du -sh` 與 `ls -lh` |
| 從外部手動刪除 LINE `Cache` 目錄或整包容器的實際後果（是否遺失資料、是否破壞索引、是否必重登） | 不得刪改 LINE 任何檔案；官方僅保證「App 內建清除快取」不刪對話，且 LINE 同時宣告 `keychain-access-groups` | 於隔離測試帳號／測試機備份容器後，實測外部移除快取或容器後的 LINE 啟動與對話完整性表現 |
| LINE 26.6.0 Mac 實機「設定 → 資料／聊天」各項目（`btClearCachedData`、`btClearAlbumCachedData`、建議貼圖與自動播放設定）的繁中確切名稱與清除前後容量變化 | 依限制不操作或修改 LINE 實機狀態（且官方文件有 `Chats`／`Data` 兩種寫法，`opensource_notice.txt` 標註版本亦為 `26.4.1`） | 開啟 LINE 26.6.0 設定頁面確認繁中 UI 標籤，並在授權讀取容器下比對清除前後容量 |
| PID `704` 實際執行架構是否為原生 `Apple`（而非 Rosetta `Intel`） | 雖已知系統為 `arm64` 且二進位為 Universal，但未檢視活動監視器「種類」欄或 `sysctl.proc_translated` | 打開 macOS「活動監視器」查看 `LINE` 程序的「種類」欄為 `Apple` 或 `Intel` |
| `opticlear` 文章原文（<https://opticlear.vercel.app/uninstall-line-mac/>、索引 <https://opticlear.app/guides>）與歷史路徑詳情 | shell 無網路且 `search_web` 無法直接抓取該頁面全文，搜尋索引亦查無該頁原文引句 | 用具外網之瀏覽器開啟該網址與索引頁，逐字核對廠商原句與其所列路徑 |
| <https://developer.apple.com/forums/thread/756701>、<https://developer.apple.com/forums/thread/739602> 與 [eclecticlight.co 2018-10-02](https://eclecticlight.co/2018/10/02/how-privacy-protection-is-enforced-through-the-attribution-chain/) 相關原文之逐字核對 | 公開搜尋索引未收錄前兩者完整原文，最後一篇僅能取得摘要與關鍵句 | 使用具外網之瀏覽器分別開啟上述 URL 逐字核對原文 |
