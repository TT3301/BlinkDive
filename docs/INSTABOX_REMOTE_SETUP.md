# BlinkDive × InstaBox RTX 5090 遠程加密安裝與安全配對指南

本指南讓你只用**一條命令**，就把 BlinkDive 專用視覺與語音模型服務器安裝到 InstaBox GPU（例如 RTX 5090），並透過**端到端加密 SSH 隧道 + 一次性配對碼 + SHA-256 指紋人工審核 + 本機 DPAPI 金鑰儲存**安全連接。

> **安全原則**：模型服務器僅綁定於 InstaBox 內部的 `127.0.0.1:8000`，**完全不對公網開放埠口**。所有影像、語音與控制指令都經過 InstaBox 的加密 SSH 隧道傳輸。

---

## 步驟零：先登入 InstaBox 帳號（前置強制關卡）

在建立任何加密隧道或配對之前，BlinkDive 會強制要求確認你已合法登入自己的 InstaBox 帳號：

1. 若本機尚未安裝 `instabox` CLI，先執行：
   ```bash
   npm install -g instabox
   ```
2. 執行裝置碼登入（或直接在 BlinkDive 設定頁點擊 **Sign in to InstaBox** 按鈕）：
   ```bash
   instabox login
   ```
   - 終端機會開啟瀏覽器頁面並顯示一次性裝置碼（Device Code）。
   - 在網頁輸入裝置碼，使用 **GitHub** 或 **Google** 登入完成授權。
3. 確認帳號已就緒：
   ```bash
   instabox whoami
   ```
   > 替代方案：你也可以在 InstaBox Dashboard 建立 API Key（`ibk_...`），貼進 BlinkDive 的 **InstaBox API key** 欄位（僅使用 Windows DPAPI 加密存於本機）。

---

## 步驟一：在 InstaBox 執行一鍵安裝命令

從你的電腦使用 `instabox exec`（或 SSH 登入該 GPU 機器後直接執行）：

```bash
instabox exec <你的-sandbox-名稱> -- 'mkdir -p /data/blinkdive-ai && curl -fsSL https://raw.githubusercontent.com/byte271/BlinkDive/main/scripts/gpu-server/install-instabox.sh -o /data/blinkdive-ai/install-instabox.sh && bash /data/blinkdive-ai/install-instabox.sh qwen3-vl-8b-fp8 8000'
```

> 若你的倉庫在私有分支或本機，也可以直接用 `instabox push` 推送腳本（**大檔請一律放 `/data`，避免塞爆 19 GB 根目錄 `/`**）：
>
> ```bash
> instabox push <你的-sandbox-名稱> ./scripts/gpu-server /data/blinkdive-ai/src
> instabox exec <你的-sandbox-名稱> -- 'bash /data/blinkdive-ai/src/install-instabox.sh qwen3-vl-8b-fp8 8000'
> ```

---

## 步驟二：選擇要安裝的模型（顯存與速度預估）

把上方命令中的 `qwen3-vl-8b-fp8` 換成下列任一檔位即可（以下速度為 RTX 5090 單卡預估）：

| 檔位參數 | VLM 視覺模型 | ASR 語音模型 | 預估顯存 (VRAM) | 下載大小 | 預估速度 (5090) | 建議場景 |
| :--- | :--- | :--- | :--- | :--- | :--- | :--- |
| `qwen3-vl-8b-fp8` *(推薦)* | `Qwen/Qwen3-VL-8B-Instruct-FP8` | `Qwen/Qwen3-ASR-1.7B` | **~14 GB** | ~12 GB | ~120–320 ms/step | 精度與速度最均衡，可同時看懂顏色圓點與按鈕 |
| `qwen3-vl-4b` | `Qwen/Qwen3-VL-4B-Instruct` | `Qwen/Qwen3-ASR-1.7B` | **~8–10 GB** | ~10 GB | ~80–200 ms/step | 極速回應，適合低顯存 GPU 或連續快速操作 |
| `qwen3-vl-32b-awq` | `Qwen/Qwen3-VL-32B-Instruct-AWQ` | `Qwen/Qwen3-ASR-1.7B` | **~24–27 GB** | ~22 GB | ~380–820 ms/step | 超高理解力，適合複雜網頁/多步驟任務 |
| `asr-only` | *(停用)* | `Qwen/Qwen3-ASR-1.7B` | **~4 GB** | ~3.5 GB | ~40–110 ms/句 | 只用雲端語音轉寫，視覺由本機或其他 Provider 負責 |

安裝完成後終端機會印出：
- `Fingerprint`（16 位 SHA-256 設備指紋）
- `Pairing Code`（**6 位一次性配對碼，15 分鐘內有效**）
- 服務器 PID 與日誌路徑（`/data/blinkdive-ai/logs/server.log`）

> 提示：`BLINKDIVE_API_KEY` 與配對碼會以 `chmod 600` 存在 `/data/blinkdive-ai/.pairing.env`，**不會**印在公開日誌中。

---

## 步驟三：在本機 BlinkDive 進行多段安全審核配對

1. 打開 BlinkDive → **Settings → Models → InstaBox GPU → Connect**。
2. 選擇模型或直接點擊 **Evaluate**（系統會自動評估 GPU 顯存、下載大小與預估推論速度）。
3. 填入：
   - **Sandbox**：例如 `my-gpu-sandbox`
   - **Port**：`8000`
4. 點擊 **Pair & connect**，BlinkDive 會依序執行 **5 關多層加密安全審核**：
   1. **關卡 1/5（InstaBox 帳號登入驗證）**：透過 `instabox whoami --json`（或 DPAPI API Key）強制確認帳號已合法登入；未登入時會阻止連線並引導你點擊 **Sign in to InstaBox**。
   2. **關卡 2/5（硬體性能評估）**：自動讀取 GPU / VRAM / CPU / RAM / `/data` 空間並預估可跑模型；若為純 CPU 或顯存/空間不足，立即顯示 **「目前機子無法使用」**。
   3. **關卡 3/5（端到端加密 SSH 隧道）**：啟動僅綁定 `127.0.0.1` 的 SSH 加密隧道（不開公網埠、無 Shell 注入）。
   4. **關卡 4/5（InstaBox 裝置授權碼雙重確認）**：BlinkDive 會在本機顯示專屬授權指令：
      ```bash
      blinkdive pair - XXXX-XXXX
      ```
      請**在你自己的 InstaBox 機器終端機**輸入該指令，系統會跳出**兩次安全確認**：
      - 第 1 次：`確定需要授權此裝置嗎？請輸入 Y（輸入其他任何內容自動取消）`
      - 第 2 次：`⚠️ 請不要輸入別人的授權碼！確定授權碼 XXXX-XXXX 並啟用存取權限嗎？請再次輸入 Y（其他任何輸入自動取消）`
      輸入任何非 `Y` 的內容都會立即自動取消配對。
   5. **關卡 5/5（人工最終審核與解鎖模型列表）**：彈窗確認 **帳號、Sandbox、GPU、顯存、模型與指紋** 後，才會以 Windows DPAPI 加密儲存 Token、**自動檢查現有模型並顯示模型列表**，且此時才會解鎖 **「Add model」** 功能！

---

## 步驟四：撤銷與疑難排解

- **中斷連線**：點擊 **Disconnect tunnel**，或直接關閉 BlinkDive，程式會自動終止整棵 `port-forward` SSH 程序樹。
- **輪換金鑰 / 重新配對**：在 InstaBox 重新執行 `install-instabox.sh`，會立即重新產生 256-bit `BLINKDIVE_API_KEY` 與新的一次性 6 位配對碼。
- **檢查服務狀態**：
  ```bash
  instabox exec <sandbox> -- 'curl -sS http://127.0.0.1:8000/health; echo ""; tail -n 30 /data/blinkdive-ai/logs/server.log'
  ```
- **警告 `/ is 100% full`**：請確保所有虛擬環境、Hugging Face 快取與暫存檔都位於 `/data/blinkdive-ai`，不要放在 `/tmp` 或 `/root`。
- **低端模型定位準確度強化**：BlinkDive 已內建 `skills/blinkdive-grounding/SKILL.md` 定位技能與防「空頭承諾」攔截器；連接 InstaBox 的 `Qwen3-VL-8B-Instruct-FP8` 後，還可直接用截圖精準辨識顏色圓點（如 iPhone 藍色選項）並以 `captureRect` 1:1 對齊點擊。
