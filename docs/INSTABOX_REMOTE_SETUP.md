# BlinkDive × InstaBox GPU 遠程加密安裝與安全配對指南

本指南讓你用**一條命令**把 BlinkDive 專用視覺與語音模型服務器安裝到 InstaBox GPU（例如 RTX 5090），並在 Windows 端 **Settings → Models → InstaBox GPU** 透過 **5 關多層加密審核**（帳號驗證 + 硬體 VRAM 評估 + `127.0.0.1` SSH 加密隧道 + `blinkdive pair` 雙重 `Y` 授權 + SHA-256 指紋人工審核）安全啟用。

> **安全原則**：模型服務器僅綁定於 InstaBox 內部的 `127.0.0.1:8000`，**完全不對公網開放埠口**。所有影像、語音與控制請求都經過 InstaBox 的端到端加密 SSH 隧道傳輸，Bearer Token 僅以 Windows DPAPI 加密儲存在你的本機使用者帳號中。

---

## 步驟零：登入 InstaBox 帳號（強制前置關卡）

建立任何隧道或配對前，BlinkDive 會先確認你已登入自己的 InstaBox 帳號：

1. 若本機尚未安裝 `instabox` CLI：
   ```bash
   npm install -g instabox
   ```
2. 執行裝置碼登入（或直接在 BlinkDive **Settings → Models → InstaBox GPU → Sign in** 點擊登入）：
   ```bash
   instabox login
   ```
   - 終端機會開啟瀏覽器頁面並顯示一次性裝置碼，使用 **GitHub** 或 **Google** 登入完成授權。
3. 確認帳號就緒：
   ```bash
   instabox whoami
   ```
   > 替代方案：也可在 InstaBox Dashboard 建立 API Key（`ibk_...`），展開 **Advanced options** 貼進 **InstaBox API key** 欄位（僅以 Windows DPAPI 加密保存）。

---

## 步驟一：在 InstaBox 執行一鍵安裝命令

從本機使用 `instabox exec`（或 SSH 進入該 GPU 機器後直接執行）：

```bash
instabox exec <你的-sandbox-名稱> -- 'mkdir -p /data/blinkdive-ai && curl -fsSL https://raw.githubusercontent.com/byte271/BlinkDive/main/scripts/gpu-server/install-instabox.sh -o /data/blinkdive-ai/install-instabox.sh && bash /data/blinkdive-ai/install-instabox.sh qwen3-vl-8b-fp8 8000'
```

> 若使用本機尚未推送的修改版本，可直接推送腳本（**所有模型與環境請一律放在 `/data`，避免塞滿 19 GB 根目錄 `/`**）：
>
> ```bash
> instabox push <你的-sandbox-名稱> ./scripts/gpu-server /data/blinkdive-ai/src
> instabox exec <你的-sandbox-名稱> -- 'bash /data/blinkdive-ai/src/install-instabox.sh qwen3-vl-8b-fp8 8000'
> ```

---

## 步驟二：模型檔位、顯存與速度預估

將上方命令中的 `qwen3-vl-8b-fp8` 替換為以下任一檔位即可（以下速度為 RTX 5090 單卡預估）：

| 檔位參數 | VLM 視覺模型 | ASR 語音模型 | 預估顯存 (VRAM) | 下載大小 | 預估速度 (5090) | 建議場景 |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| `qwen3-vl-8b-fp8` *(推薦)* | `Qwen/Qwen3-VL-8B-Instruct-FP8` | `Qwen/Qwen3-ASR-1.7B` | **~14 GB** | ~12 GB | ~120–320 ms/step | 精度與速度最均衡，可精準辨識顏色圓點、選取狀態與按鈕 |
| `qwen3-vl-4b` | `Qwen/Qwen3-VL-4B-Instruct` | `Qwen/Qwen3-ASR-1.7B` | **~8–10 GB** | ~10 GB | ~80–200 ms/step | 極速回應，適合低顯存 GPU 或連續快速操作 |
| `qwen3-vl-32b-awq` | `Qwen/Qwen3-VL-32B-Instruct-AWQ` | `Qwen/Qwen3-ASR-1.7B` | **~24–27 GB** | ~22 GB | ~380–820 ms/step | 高階理解力，適合複雜多步驟網頁配置 |
| `asr-only` | *(停用)* | `Qwen/Qwen3-ASR-1.7B` | **~4 GB** | ~3.5 GB | ~40–110 ms/句 | 僅雲端語音轉寫，視覺由本機或其他供應商負責 |

安裝完成後會自動安裝 `/usr/local/bin/blinkdive` CLI，並將 256-bit `BLINKDIVE_API_KEY` 以 `chmod 600` 存於 `/data/blinkdive-ai/.pairing.env`（不會寫入公開日誌）。

---

## 步驟三：在 BlinkDive 進行 5 關安全審核配對

1. 打開 BlinkDive → **Settings → Models → Direct connections → InstaBox GPU → Connect**。
2. 填入 **Sandbox**（例如 `my-gpu-sandbox`）與 **Port**（預設 `8000`）。
3. 可先點擊 **Evaluate** 查看該機器的 GPU / 顯存 / 磁碟相容性評估。
4. 點擊 **Pair & connect**，系統會依序執行 **5 關安全審核**：
   1. **關卡 1/5（帳號驗證）**：透過 `instabox whoami --json`（或 DPAPI `ibk_` API Key）驗證已合法登入。
   2. **關卡 2/5（硬體性能評估）**：自動讀取 GPU、VRAM、CPU、RAM 與 `/data` 可用空間；若為純 CPU 或顯存／磁碟不足，立即顯示無法使用並阻止安裝。
   3. **關卡 3/5（端到端加密 SSH 隧道）**：啟動僅綁定本機 `127.0.0.1` 的 SSH 轉發隧道。
   4. **關卡 4/5（反向裝置授權碼雙重確認）**：BlinkDive 畫面上會顯示一次性指令：
      ```bash
      blinkdive pair - XXXX-XXXX
      ```
      請**在你自己的 InstaBox 機器終端機**輸入該指令，CLI 會進行**兩次安全確認**：
      - 第 1 次：確認是否授權此裝置，必須輸入大寫 `Y`（其他任何輸入自動取消）。
      - 第 2 次：提醒**切勿輸入別人的授權碼**，再次輸入大寫 `Y` 才放行。
   5. **關卡 5/5（內嵌審核卡片與模型解鎖）**：Settings 內直接展開綠色審核卡片顯示 **帳號、Sandbox、GPU、顯存、模型與 16 位 SHA-256 指紋**，點擊 **Approve & use** 後：
      - 以 Windows DPAPI 加密儲存 Bearer Token；
      - 直接將 **`InstaBox · <model>`** 設為 `Models` 頁最上方的啟用中模型；
      - 自動載入並顯示遠端 **Installed models on InstaBox** 列表（可點 `Use` 一鍵切換模型，並解鎖 **Add model**）。

---

## 步驟四：中斷連線、模型切換與疑難排解

- **切換模型**：在 **Models** 頂部活躍模型列下拉切換，或在 **Installed models on InstaBox** 點任一模型的 **Use**。
- **中斷連線**：點擊頂部 **Disconnect**（或關閉 BlinkDive），會自動關閉 SSH 隧道程序樹。
- **輪換金鑰**：在 InstaBox 重新執行 `install-instabox.sh`，會立即重新產生 256-bit `BLINKDIVE_API_KEY`。
- **檢查服務健康狀態**：
  ```bash
  instabox exec <sandbox> -- 'curl -sS http://127.0.0.1:8000/health; echo ""; tail -n 30 /data/blinkdive-ai/logs/server.log'
  ```
- **磁碟空間提醒**：請確保 Hugging Face 快取、venv 與模型檔全數放在 `/data/blinkdive-ai`，避免佔滿系統根目錄 `/`。
- **視覺定位與防死循環**：BlinkDive 已內建純英文定位技能（[`skills/blinkdive-grounding/SKILL.md`](../skills/blinkdive-grounding/SKILL.md)）與重複點擊／滾動邊界熔斷機制；連接 `Qwen3-VL-8B-Instruct-FP8` 後可直接以截圖精準點擊顏色選項並識別已選取狀態 `[SELECTED]`。
