# Windows 竞争核查：把真实优势做出来

## 谁是首要对手

最符合 18k 线索的是 [Freefall](https://github.com/walidboulanouar/freefall)，本次查看 GitHub 首页约 **23.7k** 星。读的发行版是 [v0.3.0，8fc22dd](https://github.com/walidboulanouar/freefall/releases/tag/v0.3.0)，不是只看首页。它已发 Windows x64 MSI 预览（未签名），也有 Linux 预览；不能把“支持 Windows”作为 BlinkDive 独占。OpenAI [Skydive](https://openai.com/index/meet-skydive/) 是 Mac 原生体验参照，不等于 Windows 市场的全部。也抽查了 [Valen Open Skydive](https://github.com/Valen-Team/open-skydive)、[ThinkFlowLab openSkydive](https://github.com/ThinkFlowLab/openSkydive) 与 [Hari OpenDive](https://github.com/BOT-HARI-01/opendive)，各自公开描述已覆盖本地语音、热切换接管或多模型中的一项或多项；不能宣称单项首创。

### Freefall 到底做对了什么

- 它不是把所有工作交给一只大模型。Python brain 负责规划、决策与时序，客户端负责采集和执行。语言模型慢时，焦点能先出现，用户不会一直盯空白。它有本地常见快捷键，能完全跳过 planner；对高层任务则用 planner，Jev 等结构化决策器另查风险、目标变化或完成情况。
- Windows Rust 客户端分开处理 Windows Graphics Capture 和 UIA 语义。标准控件有 Invoke/Toggle/Select/Value 等语义操作；只有需要物理操控时才使用 SendInput。比起每一步重新截图、扫全树再挪鼠标，这条路径在原生控件上有很强的延迟潜力。实现位置是发行版的 `clients/windows/src/win/{capture,ax,input}.rs`。不等于每个 Windows App、每个语义动作都支持。
- Live 不是简单地上传转写。发行版包含 `src/freefall/live/interactions.py` 和 `agent.py`：区分 Gemini 双工的打断事件行为，语音一开始能取消工具。它的 README 同时写明 Live 仍是预览，因此不能从功能清单推论质量已过关。
- 实际运行其公开离线基准：5 类 × 3 次，使用 Freefall 自己的假模型、假决策器和模拟 App，不接触真实桌面。中位的“说完→第一动作”分别是滚动 878 ms、搜索 2009 ms、点击 2430 ms；滚动 0 planner 请求，搜索和点击 1 次。**这是对方路径和速度来源的证据，不是 Freefall Windows 跑分，更不是 BlinkDive 领先证据。** 它故意注入 300 ms STT、1200 ms 模型起始时间和 400 ms 决策延迟。公开 [BENCHMARKS](https://github.com/walidboulanouar/freefall/blob/v0.3.0/BENCHMARKS.md) 也把合成测试与模型任务分开。

### 定位和成本

第一批用户不是想找另一个通用聊天助手的人。我会先选 **做重复桌面操作、但不愿一直共享屏幕的人**：一条已经验证过的多步任务，用自然语音或短命令启动，已知步骤由本地执行，有改口时停，界面不对时问，最后告诉用户哪一步实际完成。优势必须做成“跑完一项工作快且可控”，而不是“也能用 Gemini”。

Jev 是低价的结构化判断，不是语音模型。[TypeSafe 官方](https://typesafe.ai/pricing)列明 $0.042/百万输入 token、输出免费；若每个判断 1000 个输入 token，$1 理论上约 23,800 次判断，不包含前面的转录、语音会话、模型规划、截图 token 或重试。此次限时 1.16 促销不计为长期成本。BlinkDive 自己的 macOS `JevChoice` 与 Windows `JevModel` 已走单目标选择；不能把这条路和完整人声/多步计划的成本混在一起。正式对照算**每个成功工作流的端到端费用**，不是比某个模型单价。

本轮 macOS 增加可保存的同 App 本地例程：例如在浏览器前台键入
`Save routine Dark layout: Click Settings then click Dark then verify Dark mode enabled`；
第二次只输入 `Run routine Dark layout`。保存不点任何东西，不导出屏幕；重跑还是要看实际控件并重新确认。如果结果本来就可见，直接停，不冒充成功。这是可测试定位，不是经过用户验证的市场结论；也不等于 Freefall 或系统快捷指令做不到。

## Windows 差在哪，以及本轮确实改了什么

| Windows 差距 | 本轮处理 |
| --- | --- |
| 公共 main 的 WPF 构建失败 | 在公开 `beee0d6` 实际重现 CS7036：旧系统语音取消调用没有传所需参数。累积本地候选已有修复，能交叉发布 x64 程序。 |
| 语音链路比 macOS 薄 | Windows 本地主要是 System.Speech en-US；当前 Gemini 模式是听写后审阅，不是双工对话。没有拿系统朗读冒充 GPT-Live。优先把启动、识别、确认、送达、可见结果各段分开定位，再换 STT 或播放栈。 |
| Windows 多步与读屏不一致 | Windows 新增 `Local task …` 与明确的 `Task Click … then …` 离线路由，多步一定确认；Find 改口不能变 Click。Windows 尚未实现此轮 macOS 的本地保存/调用例程。 |
| 固定空等叠加慢 UIA/OCR | 原循环每次先等 50 ms 再读。新版第一读立即开始，读取时间计入两次观察间隔，保留至少两次独立读和总时限；不删除指针移入后的检查。比如读耗时 120 ms 时，不再额外固定睡 50 ms。是已移除的人工等待，不是声称整台电脑快了 50 ms。 |
| 越序验证与人工接管 | 将还不该出现的后续标签纳入检查；指针移入重新读后再查允许派发，不能为了快用旧坐标直接点。仍需原生机器验证窗口切换、DPI、覆盖和外放。 |

## 怎么拿到超过对手的证据

第一关用同一 Windows 11 x64、同一浏览器、同一 100%/150% 显示组合、同样确认策略。拿 BlinkDive 前后两个私下构建和 Freefall v0.3.0，在无真实个人资料的页面上跑。先用同一明确文字命令消除语音模型变量，再另跑同一个真人录音（先征同意）。预热和冷启动分开，计“换窗口时没点错”而不只计成功操作速度。至少每组 20 次，随机交替；报告成功/停止率、p50/p95、为一次成功花的 API 用量，锁定硬件和模型版本。只要误点击或跳过确认仍发生，本轮就不拿速度当胜利。

目标：风险/歧义不劣于对照，重复任务总时间 p95 至少快 20% 或云端请求少至少一半，并且首次配置的成本算进去。若测不出优势，先不做“比 Freefall 好”的宣传。正式 Windows 的最高价值后续是比较语义动作和鼠标路径，在证明目标身份及不抢焦点后才将部分控件切到 UIA 原生 pattern，不照搬、不跳过确认。
