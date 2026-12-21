# BlinkDive Windows 稳定性与分段计时

## 合在这一次的修复

| 情况 | 这版行为 |
| --- | --- |
| 某个 App 的 Windows UI Automation 卡死，用户重试 | 等待有上限；同一进程只允许一个实际读任务，不会因为上次等超时就再启动一叠后台读。全局最多两个；占用直到原生调用真的回来。取消后的旧结果不会送到当前命令。 |
| Gemini 听写发送太慢 | 音频排队溢出就弃掉这次断开的句子并提示重说，不把缺词的转写当完整指令；失败前排队的最终回调不能重新填回确认框。这个路径仍然只是 Gemini 听写，不是双工语音。 |
| 开口时没固定目标，或者识别结束前换窗口 | 点击、输入、滚动和 Find 需要原窗口还在；Ask 与 Stop 不执行桌面动作，不要求原窗口。 |
| 前半句是 Find，识别器把最后一版改成了 Click | 本次听写保持只读，只有明确的新 Find 指向和 Stop 可以更新；换一轮再接收点击命令。 |
| 多步进行时按 Esc，然后误按 Return | 已确认过的整串命令在开始执行时清掉，不留在输入框重跑。已经发出去的点击不能撤回。 |
| 100%／150% 混合缩放，副屏在左边或上方 | Dock 位置用 Windows 的物理像素坐标；只把控件尺寸和边距按缩放换算。DPI 改变后重新摆一次，原生显示还要在双屏上验证。 |
| 想知道慢在听写、确认、UIA、OCR 还是送入系统 | 可选本地阶段计时。默认关闭，不采集原文、窗口、路径、音频、截图，也不会发网络。 |

| 視覺定位、多步卡死與主題切換 | `GroundingSkill` 全面改為純英文提示詞並加入 `[SELECTED]` 選取狀態、重複點擊／滾動邊界／無變化熔斷器與每螢幕 DPI 座標校正；設定頁移除會造成亮→暗卡死的實驗性 `ThemeMode`，改用凍結筆刷即時切換並納入 `--smoke-test` 與 `--settings-audit` 驗證。 |

以上全部修正與驗證均已整合至 `main` 分支，並透過 `scripts/publish-windows.ps1` 完成自包含單檔發布與潔淨環境 8 項 `--smoke-test`（`279 / 279` 單元測試全過）。

## Windows 先怎么试

先退出当前 BlinkDive 托盘程序，再解压 `BlinkDive-0.2.0-Windows-x64.zip`（或运行本地构建 `dist\windows-0.2.0\release\BlinkDive\BlinkDive.exe`），x64 自包含，不需要安装 .NET 运行时。程序未签名；不要改变学校或工作电脑的安全策略，策略拦截时用自有隔离测试机或自行从源码构建。

用浏览器打开 `WindowsParity.html`，让它在前台，再叫出 BlinkDive。先打字，不开模型、不填 Key：

```text
Local task Click Settings then click Dark then verify Dark mode enabled
```

- **Standard**：确认前 0 次，确认后 2 次，出现 Dark mode enabled。
- **Slow**：Settings 后按 Esc，等 Dark 出现仍是 1 次；再按 Return 不重跑。
- **Duplicate / Premature result**：只点 Settings；重名、或应在最后才出现的结果提前出现，都要停止而不是猜。
- **Hover changes target**：鼠标移入才变的按钮不应被点到。开始时把鼠标放在页面其他位置。
- 再做一次混合 DPI（例如左右 100%/150%）和语音改口；用自带本地听写或打字，不需要模型。找不到麦克风／英语系统语音包不算模型质量失败。

## 分段日志怎么开

完全退出托盘程序。在该 Windows 目录的 PowerShell 跑：

```powershell
$env:BLINKDIVE_LOCAL_TIMINGS = "1"
Start-Process -FilePath ".\candidate\BlinkDive.exe"
```

在测试页只用假数据。日志在 `%LOCALAPPDATA%\BlinkDive\Diagnostics\timings.tsv`。
每次显式开计时后启动会覆盖上一次日志；想做对照先把上一份另存。
退出后 `Remove-Item Env:BLINKDIVE_LOCAL_TIMINGS`，正常打开不会记录。
日志只有随机回合编号、固定阶段名和相对该回合起点的微秒，达到上限便不再记录。

直接用记事本看 TSV，或在有 Python 3 的电脑上：

```powershell
python .\windows-timing-summary.py "$env:LOCALAPPDATA\BlinkDive\Diagnostics\timings.tsv"
```

- `PreviewReady` 表示结果已解析，不保证这一刻像素已画到屏幕。
- `Confirmed` 在用户实际按确认时记录。不要把 `PreviewReady → Confirmed` 加进纯机器速度。
- `InputSent` 是输入交给系统，不代表目标软件已经处理。判断做成了看 `ResultVerified` 或测试页收条。
- 语音有启动、第一次识别和最终转写。这里不是从真实人声端点计时，显式审阅语音时段也可能分成两个编号。
- 没有可靠的真机序列就不报告端到端 p95，更不能拿 Freefall 的离线模拟表换算成胜负。

同一个测试页、同一台机器、同一确认策略，每种至少 20 对、冷／热分开，再比 Freefall。若磁盘日志没有生成，不会阻拦正常操作。表不需要寄或上传，只有你愿意分享验证结果时再发。
