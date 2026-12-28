# LaunchPad 使用指南

LaunchPad 是獨立開發的 Swift／AppKit 啟動台，支援 macOS 14 以上、Apple 晶片和 Intel，提供繁體中文與英文介面。

## 安裝與更新

1. 結束舊版，下載 [GitHub Releases 的最新 DMG](https://github.com/kimi7011/LaunchPad/releases/latest)。
2. 要供整台 Mac 共用，請執行 `Install LaunchPad.pkg` 並完成管理員授權。安裝包只會在 `/Applications` 安裝 `LaunchPad.app`，沒有安裝指令稿。也可把 App 拖到 `Applications`。
3. 退出 DMG 後，每個帳號從「應用程式」打開 LaunchPad 一次。2.0.1 起，新安裝會自動登記登入項目並啟用四指或五指捏合。下次登入時會在背景啟動。直接從 DMG 試用不會登記登入項目。

**登入設定**　按 `⌘ ,` 在「啟動」可分別關閉登入項目或手勢。升級自 2.0.0 會保留原設定。若 macOS 要求核准，請在「系統設定 → 一般 → 登入項目與延伸功能」允許 LaunchPad。程式會尊重使用者在系統設定中停用的選擇。[Apple 登入項目說明](https://developer.apple.com/documentation/servicemanagement/smappservice/status-swift.enum/requiresapproval)

**從 LunchPad 1.x 升級**　2.0.2 起提供舊檔名的相容下載。若使用 `/Applications/LunchPad.app` 1.1.0，可在舊版選「檢查更新」。若舊版裝在其他位置、沒有更新功能或下載失敗，請打開新版 DMG，執行 `Install LaunchPad.pkg` 或拖曳 `LaunchPad.app`。

首次升級會從 `~/Library/Application Support/LunchPad/layout-v1.json` 讀取排列與檔案夾，並沿用格線、快速鍵、螢幕角落、Dock 與選單列圖像、手勢及自動檢查更新的設定。原本只用四指捏合的使用者仍使用四指。已有 LaunchPad 版面時會優先保留，想改用舊版排列可在「管理 → 從檔案匯入」選取舊檔。

舊版 App、版面和偏好設定都會保留。登入項目需分開設定，請關閉 LunchPad 的登入項目並結束舊版，再依需要於 LaunchPad 的「啟動」開啟登入時自動啟動，以免兩版同時接收手勢或占用快速鍵。

**簽章**　公開版本使用臨時 App 簽章，安裝包未簽署，未經 Apple 公證。macOS 可能會阻擋開啟。下載頁提供 SHA-256 供核對，也可以自行建置。

啟動後與執行期間每小時透過 GitHub 檢查正式版。可右鍵點選選單列圖像，關閉自動檢查或手動檢查。選擇更新後會核對檔案大小和 GitHub 提供的 SHA-256，掛載 DMG，並開啟安裝程式或顯示拖曳位置。雜湊核對無法取代開發者簽章。

## 手勢與叫出方式

預設接受四指或五指捏合。按 `⌘ ,` 在「啟動」也能單選三指、四指或五指。向內捏合開啟，向外張開收起。緩慢捏合會預覽進度，未達門檻時放開可取消。請讓 LaunchPad 保持執行。

若同時出現內建的「App」，可在「系統設定 → 觸控式軌跡板 → 更多手勢」關閉「App」，保留「顯示桌面」。也能選不同的手指數量。這些系統選項由使用者控制。[Apple 手勢設定說明](https://support.apple.com/zh-tw/guide/mac-help/mh35869/mac)

啟用手勢後，LaunchPad 會在 macOS 偵測到觸控板連接或移除時更新裝置清單。無線觸控板可在登入後才開機，斷線後由 macOS 重新連接即可恢復手勢。未偵測到裝置時，會先間隔 2、4、8 秒重試，接著每分鐘檢查一次。關閉手勢、休眠或切換至其他使用者時會停止偵測。也可在「啟動」按「重試」立即檢查。

全域手勢使用非公開的 `MultitouchSupport` 介面。觸控資料只在本機記憶體中處理。系統更新可能影響相容性。[手勢實作](Sources/Trackpad.swift) · [裝置偵測](Sources/TrackpadConnection.swift) · [觸控資料格式參考](https://github.com/calftrail/TrackMagic/blob/master/MultitouchSupport.h)

| 操作 | 方法 |
| --- | --- |
| 顯示或隱藏 | `⌥ 空白鍵`、Dock、選單列圖像或自訂螢幕角落。可改快速鍵或選 F4，部分鍵盤需按 fn + F4 |
| 快速開啟 | 右鍵點 Dock 圖像，預設依名稱列出 App，也可只顯示最近使用的 App |
| 搜尋 | 直接輸入名稱、別名、拼音、首字母或多個關鍵字。方向鍵和 `Tab` 選取，`Return` 打開 |
| 在 Finder 顯示 | 右鍵選取，或按 `⌘ Return` |
| 翻頁 | 兩指滑動、滾輪、滑鼠側鍵、拖曳空白處、按頁面圓點或 `⌘ ← / →` |
| 返回 | `Esc` 取消拖曳、選取或搜尋，離開檔案夾或收起面板。`⌘ W` 隱藏，`⌘ Q` 結束 |

## 瀏覽與整理

- 「瀏覽」可切換全螢幕、小視窗、垂直捲動以及顯示螢幕。可記住上次位置、一律回首頁或指定幾秒後回首頁。全螢幕可遮住 Dock，不改變系統 Dock 設定。
- 格線可設 5 至 9 欄、4 至 7 列。「外觀」可調整桌布模糊或玻璃強度、分別隱藏 App 和檔案夾名稱，以及切換 Dock 火箭圖像。macOS 26 起使用原生玻璃元件。圖像由系統提供，深色和透明效果依系統與個別 App 而異。
- 在空白處按右鍵切換排序或瀏覽方式。「管理」提供名稱、加入日期、最近開啟、使用頻率與圖像顏色排序。切回「自訂」可取回手動順序。使用記錄來自可取得的系統索引及本機開啟記錄。
- 「重新排列」會先備份，再改寫自訂排列。可將檔案夾置前、置後、解散全部，或清除空格。自訂模式下拖到插入線排序，啟用「允許留白」可自由擺放。拖到頁面邊緣停留可跨頁，最後一頁右側可新增分頁。
- 把 App 拖到另一個圖像中央可建立檔案夾或合併。按標題改名，拖出可移除成員。按住 `⌘` 點選或框選多個項目，再拖曳或按右鍵。單一 App 可拖到 Dock。
- 右鍵設定別名或隱藏。清空別名可恢復原名。在「管理」可找回隱藏項目，並加入或移除額外掃描目錄。按 `⌘ R` 重新掃描。
- **解除安裝會將實際 App 移到垃圾桶。** 僅適用於 `/Applications` 或 `~/Applications` 第一層符合條件的第三方 App。確認前會顯示路徑。相關檔案預設不勾選，僅列出使用者資源庫中符合套件識別碼的部分項目。使用中、有多份 App 或無法辨識時會略過清理。請先檢查是否含需要保留的資料。

## 版面備份與匯入

「管理」可匯出 JSON，包含格線、排列、檔案夾、隱藏清單與別名。匯入時會先列出符合數量，確認後備份原版面。原生資料庫以唯讀方式開啟，無法找到時可從檔案匯入。

| 格式 | 支援範圍 |
| --- | --- |
| LaunchPad JSON | 1.x 排列與 2.x 版面備份 |
| Apple Launchpad | 仍存在的本機資料庫或備份的 `db`，依目前格線還原頁面及檔案夾 |
| LaunchNext | 部分含 `ZPAGEENTRYDATA` 的 `Data.store`，依 App 路徑比對。已用模擬資料測試，其他結構可能無法匯入 |

不支援未公開的 LaunchOS 專屬備份。匯入前可先調整格線並連接外接磁碟。備份可能含本機路徑，分享前請檢查。

本機版面存於 `~/Library/Application Support/LaunchPad/layout-v2.json`。偏好設定屬於各自的 macOS 帳號。掃描 `/System/Applications`、`/Applications`、`~/Applications`、指定目錄及部分系統工具，依實際路徑去重，略過套件內巢狀 App。暫時離線的 App 會保留資料。更新檢查不傳送 App 清單、搜尋內容或排列。

如需移除 LaunchPad，先關閉登入項目並退出，再把 App 移到垃圾桶。若曾關閉系統手勢，可在「更多手勢」恢復。保留個人資料夾可供日後重新安裝使用。

## 建置與測試

使用 Xcode 26 或同版 Command Line Tools，在登入圖形桌面的 Mac 上執行。無第三方套件依賴。

```sh
./Scripts/test.sh
./Scripts/build.sh
./Scripts/package.sh
./Scripts/test-package.sh
./Scripts/source.sh
```

測試使用暫存版面和偏好設定，另會讀取本機 App 清單。損毀檔案復原測試會產生預期的讀取錯誤訊息。重連測試模擬裝置事件與時間。`./Scripts/test.sh --preview` 會在 `build/` 產生本機畫面，這些圖片不會進入發行檔。通用 App 位於 `build/`，DMG 與原始碼 ZIP 位於 `dist/`。有開發者憑證時，可設定 `APP_SIGN_IDENTITY`、`PKG_SIGN_IDENTITY` 和 `NOTARY_PROFILE` 進行簽署及公證。

**發行相容版本**　請將 `LaunchPad-<版本>.dmg`、`LunchPad-<版本>.dmg` 及各自的 `.sha256` 一併上傳到同一個 `v<版本>` GitHub Release，並保留舊儲存庫網址的轉址。兩個 DMG 內容相同，內含供 1.1.0 開啟的隱藏安裝包 `Install LunchPad.pkg`。`test-package.sh` 會核對檔名、雜湊、安裝包內容與 App 簽章，不會安裝 App。

原始碼採 [MIT 授權](LICENSE)。功能設計參考 [LaunchOS 功能頁](https://launchosapp.com/zh-TW/features/)，版面讀取參考 [LaunchNext 資料結構](https://github.com/RoversX/LaunchNext/blob/main/LaunchNext/AppStore.swift)。本專案與 Apple、LaunchOS 或 LaunchNext 無隸屬關係。
