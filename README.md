# LunchPad

在 macOS 26 及後續版本上，透過全螢幕圖像格線、搜尋、分頁和檔案夾，找回熟悉的 Launchpad 操作方式。LunchPad 以 Swift 和 AppKit 撰寫，提供繁體中文與英文介面。最低系統版本為 macOS 14，同一份 App 支援 Apple 晶片和 Intel 處理器。

## 安裝

[下載最新正式版 DMG](https://github.com/kimi7011/LunchPad/releases/latest)

## 自動更新

從 1.1.0 起，LunchPad 啟動後及執行期間每小時透過 GitHub 公開 API 檢查正式版。GitHub 會收到一般網路請求，不會收到 App 清單或排列。可從選單列關閉「自動檢查更新」，或在設定按「檢查更新…」。新版提醒會顯示最近三版說明，可選擇立即更新、稍後或略過此版本。

按「立即更新」後，程式會比對 GitHub Release 提供的檔案大小及 SHA-256。安裝在 `/Applications/LunchPad.app` 的版本會開啟 macOS 安裝程式並退出，請完成授權後重新開啟。其他位置請依提示拖曳替換。保留既有排列和設定。校驗無法取代開發者簽章。1.0.0 使用者須先手動安裝一次。

## 首次安裝

更新前請先結束舊版。打開 `LunchPad-1.1.0.dmg` 後，選擇其中一種安裝方式。

- **安裝給這台 Mac 的所有使用者**　打開 `Install LunchPad.pkg`，依指示完成管理員授權。安裝包只會把 `LunchPad.app` 裝到啟動磁碟的 `/Applications`，沒有安裝指令稿或常駐的系統服務。
- **手動安裝**　將 `LunchPad.app` 拖到視窗內的 `Applications` 資料夾。

退出磁碟映像檔，從「應用程式」打開 LunchPad。若要固定在 Dock，請在圖像上按右鍵，選擇「選項」→「保留在 Dock」。每位使用者都可以在 LunchPad 設定中個別開啟「登入時打開 LunchPad」。

> 本機預設建置使用臨時簽章，安裝包未簽署，兩者都未經 Apple 公證。macOS 可能會阻擋下載的檔案。請先確認來源與發布者提供的 SHA-256，或自行檢閱原始碼並在 Mac 上建置。

## 觸控式軌跡板

1. 打開 LunchPad，按 `⌘ ,`，開啟「四指捏合手勢」。也可以從選單列開啟。此功能預設關閉。
2. 等設定畫面顯示「已連接觸控式軌跡板」。用拇指和另外三根手指向內捏合，即可從其他 App 叫出 LunchPad。放開後再用四指向外張開即可收起。使用期間請讓 LunchPad 保持執行。
3. 在格線或檔案夾上用兩指左右滑動可翻頁，兩指向外張開可返回上一層。這兩項操作不需要啟用四指手勢。

如果「App」或「顯示桌面」同時出現，請到「系統設定」→「觸控式軌跡板」→「更多手勢」，關閉與你使用方式衝突的系統手勢。[Apple 的手勢說明](https://support.apple.com/zh-tw/102482)提供各項設定的示範。LunchPad 不會代你更改系統設定。連接外接觸控板後若偵測不到，請在設定按「重試」或重新開關四指手勢。

全域四指辨識使用 macOS 的非公開 `MultitouchSupport` 介面，系統更新後可能需要調整。只有開啟此選項時才註冊觸控回呼。程式在記憶體內計算四指間距與方向，不保存或上傳觸控紀錄。若介面無法使用，仍可透過 Dock、選單列、熱點角落或快速鍵叫出。開發者可在 [Trackpad.swift](Sources/Trackpad.swift) 查看載入和釋放方式，以及[資料格式參考](https://github.com/calftrail/TrackMagic/blob/master/MultitouchSupport.h)。

## 日常操作

| 想做的事 | 操作 |
| --- | --- |
| 顯示或隱藏 | LunchPad 執行期間按 `⌥ 空白鍵`，或點選選單列圖像 |
| 搜尋與開啟 | 直接輸入名稱，使用方向鍵或 `Tab` 選取，按 `Return` 開啟。可用 `⌘ F` 聚焦搜尋欄 |
| 翻頁 | 在觸控式軌跡板左右滑動、捲動滑鼠滾輪、按一下頁面圓點，或用 `⌘ ←`、`⌘ →` |
| 在 Finder 中顯示 | 按住 `⌘` 點一下 App，或選取 App 後按 `⌘ Return` |
| 調整順序 | 拖到圖像之間的插入線。移到頁面邊緣停留一下即可跨頁 |
| 建立與整理檔案夾 | 將 App 拖到另一個 App 中央。可在檔案夾內拖曳排序、編輯名稱，或把圖像拖到檔案夾外 |
| 整理 App | 長按圖像、按住 `⌥`，或在圖像上按右鍵選擇「整理 App」 |
| 重新掃描 | 按 `⌘ R`，或在空白處按右鍵選擇「重新掃描 App」 |
| 返回或離開 | `Esc` 逐步離開整理、檔案夾或搜尋。用 `⌘ W` 隱藏，用 `⌘ Q` 結束 |
| 開啟設定 | 按 `⌘ ,`，或從選單列開啟「設定」 |

**丟到垃圾桶會移除實際的 App。** 只有直接安裝在 `/Applications` 或 `~/Applications`、含 Mac App Store 收據的第三方 App 才可能顯示移除選項。確認對話框會列出檔案路徑。單純整理頁面請用拖曳，想重新開始則可在設定中選擇「重置排列」，保留所有 App。

格線預設每頁 7 欄、5 列，可調成 5 到 9 欄、4 到 7 列。若快速鍵與其他 App 衝突，可改用其他組合或 F4，部分鍵盤需同時按住 fn。也能指定螢幕角落，將游標停在該處即可顯示或隱藏。

## 整合範圍與隱私

- LunchPad 是獨立的第三方 App。安裝後保留系統內建的「App」與 Spotlight 功能，不修改 Dock 排列、系統檔案或系統快速鍵。不會匯入舊版 Launchpad 的排列，也不會同步「螢幕使用時間」的圖示狀態或遊戲控制器導覽。
- 掃描範圍包括 `/System/Applications`、`/Applications`、`~/Applications`，另會檢查 Safari 與「鑰匙圈存取」的系統路徑。相同套件識別碼只列一次。隱藏檔、深層子目錄、部分輔助程式和其他磁碟上的 App 可能不會顯示。
- 名稱、圖像與搜尋都在本機處理。程式會讀取可用的本機桌布檔來產生模糊背景，無法讀取時顯示漸層。無須螢幕錄製權限。只有啟用螢幕角落時才會定期檢查游標位置。
- 程式沒有遙測或帳號服務。每位使用者的排列儲存在 `~/Library/Application Support/LunchPad/layout-v1.json`。暫時掃描不到的 App 會隱藏並保留原有位置。偏好設定交由 macOS 的 `UserDefaults` 儲存。

## 移除

先在設定中關閉「登入時打開 LunchPad」，結束程式，再將 `/Applications/LunchPad.app` 丟到垃圾桶。這會移除所有使用者共用的 App。若有多位使用者，請各自在自己的帳號中關閉登入項目。

若要一併清除個人排列，可在 Finder 按 `⇧ ⌘ G` 前往 `~/Library/Application Support/`，把 `LunchPad` 資料夾移到垃圾桶。若要清除個人偏好設定，請在結束程式後執行 `defaults delete io.github.lunchpad.LunchPad`。保留這些資料可供日後重新安裝使用。

## 從原始碼建置

在 macOS 上安裝 Xcode 26 或同版 Command Line Tools。此專案以 Swift 6.2 編譯器的 Swift 5 語言模式及 macOS 26.2 SDK 測試。建置使用 Apple 提供的工具，不需要下載第三方套件。以下指令從專案根目錄執行。

```sh
./Scripts/build.sh
open build/LunchPad.app
```

若要同時產生 Universal App、安裝包、DMG 與校驗檔，執行以下指令。安裝包放在 DMG 內。

```sh
./Scripts/package.sh
(cd dist && shasum -a 256 -c LunchPad-1.1.0.dmg.sha256)
```

若要準備開源用的 ZIP，執行 `./Scripts/source.sh`。壓縮檔包含原始碼、測試、授權、說明和打包腳本。

版本號與最低系統版本在 `Resources/Info.plist`。調整版本號後請將校驗檔名一起換成對應版本。

### 對外發布

以自己的名義發行前，請將 `Resources/Info.plist` 的 `CFBundleIdentifier` 從範例值 `io.github.lunchpad.LunchPad` 改成自己管理的識別碼，並更新移除說明。打包指令會以這個值產生安裝包和映像檔的識別碼。

| 環境變數 | 用途 |
| --- | --- |
| `APP_SIGN_IDENTITY` | 鑰匙圈中的 Developer ID Application 簽署身分，用於 App 與 DMG |
| `PKG_SIGN_IDENTITY` | 鑰匙圈中的 Developer ID Installer 簽署身分，用於安裝包 |
| `NOTARY_PROFILE` | 已用 `xcrun notarytool` 儲存在鑰匙圈的認證設定名稱 |

如已備妥兩種簽署身分與公證設定，將下方範例換成自己的值。請勿將私鑰或認證資料提交到版本庫。

```sh
export APP_SIGN_IDENTITY='Developer ID Application: Your Name (TEAMID)'
export PKG_SIGN_IDENTITY='Developer ID Installer: Your Name (TEAMID)'
export NOTARY_PROFILE='lunchpad-release'
./Scripts/package.sh
```

指定 `NOTARY_PROFILE` 後，打包指令會將 App、安裝包和 DMG 分別送交 Apple 公證，等待結果並附加和驗證公證票證。省略這個變數即跳過公證。發布時請一起提供 `dist/` 中的 DMG 和 SHA-256 校驗檔。

## 測試

執行 `./Scripts/test.sh` 可檢查資料模型、模擬觸控輸入，以及 AppKit 視窗中的搜尋、翻頁、拖放與排列。需登入圖形桌面，測試採用暫存排列檔。加上 `--preview` 可在 `build/` 產生含本機 App 名稱和桌布的預覽圖。這些檔案不會放入 DMG 或原始碼壓縮檔。

模型測試會在暫存目錄建立測試資料，涵蓋掃描、移動、檔案夾、儲存和載入排列、部分掃描及損毀檔案復原。損毀測試會刻意觸發一次讀取失敗的記錄。加上 `--installed` 可再檢查本機安裝的 App 與中英文搜尋資料。

```sh
mkdir -p build
swiftc Sources/Catalog.swift Sources/Layout.swift Tests/ModelTests.swift -o build/model-tests
./build/model-tests
./build/model-tests --installed
```

### 發布前手動檢查

- [ ] 在測試帳號安裝 DMG 內的 PKG，退出映像檔，再從「應用程式」開啟。另用乾淨環境檢查拖曳安裝。
- [ ] 測試快速鍵、選單列、Dock、螢幕角落和登入項目。切換不同螢幕後再次測試。
- [ ] 在內建和外接觸控板上測試四指捏合、四指張開、兩指滑動，以及喚醒後再次使用。確認兩指縮放與四指平移不會叫出 LunchPad。
- [ ] 用「計算機」和 `Calculator` 搜尋同一個 App，測試輸入法選字、開啟及在 Finder 中顯示。
- [ ] 建立檔案夾、重新命名、跨頁移動、移出 App，再重新啟動確認排列有保留。
- [ ] 測試快速鍵衝突、取消移除確認視窗，以及「減少動態效果」開啟時的操作。

## 授權

程式碼採用 [MIT 授權條款](LICENSE)。LunchPad 為獨立專案，與 Apple 無隸屬關係。畫面上的 App 圖像由使用者 Mac 上已安裝的應用程式提供。
