# InstaBox 開發與測試對接說明（Windows + RTX 5090 + macOS）

本文件整理在 Windows 開發機與 InstaBox 雲端沙箱（RTX 5090 Linux GPU 與 macOS）之間協作測試 BlinkDive 的標準流程與安全規範。

## 環境分工

- **Windows 本機**：執行 `.NET 10` 建置、279 項單元測試、`publish-windows.ps1` 單檔發布與 8 項 `--smoke-test`，以及實際運行 `BlinkDive.exe`。
- **InstaBox RTX 5090（Linux GPU，`--gpu rtx5090`）**：部署 `scripts/gpu-server/server.py`（`Qwen3-VL-8B-Instruct-FP8` + `Qwen3-ASR-1.7B`），透過僅綁定 `127.0.0.1` 的 SSH 隧道提供本機 BlinkDive 視覺與語音推理。詳見 [INSTABOX_REMOTE_SETUP.md](INSTABOX_REMOTE_SETUP.md)。
- **InstaBox macOS（`--template macos`，Pro 以上，24 小時最低租期）**：執行 macOS `BlinkDive.app` 建置、實機驗證與演示錄製。**未獲使用者明確同意前，切勿自動建立 macOS 機器。**

## 程式碼與發布狀態（`main`）

目前 `main` 分支已整合並驗證以下項目：

- **純英文視覺定位與防死循環**：`GroundingSkill.cs` 與 `skills/blinkdive-grounding/SKILL.md` 全純英文提示詞（單元測試鎖定）、每螢幕 DPI 座標對齊、`[SELECTED]` 狀態辨識、重複點擊／滾動邊界／無變化熔斷器。
- **統一模型架構**：`Settings → Models` 以單一活躍模型為準，直接內建 **ChatGPT OAuth**、**InstaBox GPU（5 關加密配對 + 硬體評估 + 模型列表與 Add model）** 與 **300+ models.dev 供應商**。
- **語音系統**：支援 **BlinkDive Live（離線 Whisper + 本機 ASR）**、**Codex Live（ChatGPT Voice 雙工）**、**Gemini Live** 與免持連續對話。
- **設定介面重設計**：純黑 `#000000` 深色模式與亮色模式零卡頓即時切換、搜尋焦點佔位修復、平順滾輪阻尼、聖誕飄雪特效與 `--settings-audit` 視覺自檢。
- **macOS & iOS**：Earlybird-29M 預測式本地語音、中文指令、Keychain 密鑰儲存、Guide mode 與本地例程。

## Windows 快速驗證與打包指令

```powershell
# 1. 執行全部單元測試（279 項 + Replay 測試）
dotnet test Windows/LiveReplay.Tests -c Release
dotnet test Windows/BlinkDive.Tests -c Release -r win-x64

# 2. 發布自包含單檔並自動執行潔淨環境 8 項 --smoke-test 與黑箱啟動驗證
./scripts/publish-windows.ps1

# 3. 視覺自檢設定頁全部 5 個分頁與深／亮切換
dist\windows-0.2.0\release\BlinkDive\BlinkDive.exe --settings-audit .\audit-out
```

## InstaBox CLI 常用驗證指令

```powershell
# 安裝與檢查登入（不將 Key 寫入檔案或 Git）
npm install -g instabox
instabox whoami
instabox ls

# GPU 健康檢查（RTX 5090）
instabox exec <gpu-box> -- nvidia-smi
instabox exec <gpu-box> -- 'curl -sS http://127.0.0.1:8000/health'
```

## 安全紅線

- 切勿將 `INSTABOX_API_KEY`（`ibk_...`）、`BLINKDIVE_API_KEY` 或個人機台憑證寫入倉庫、日誌、截圖或對話紀錄。
- 切勿對公網開放模型服務埠口（一律綁定 `127.0.0.1` 並走 SSH 隧道）。
- 未經使用者明確確認，切勿建立、刪除或停止現有 InstaBox 機器。
- 確保所有大型快取與模型皆存放在 `/data`，不要塞滿系統根目錄 `/`。
