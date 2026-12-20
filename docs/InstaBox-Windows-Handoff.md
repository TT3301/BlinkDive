# InstaBox 对接说明（给 Windows 电脑上的 AI）

把这份文档整份交给那台 Windows 电脑上的 AI。它按下面的顺序做：安装 InstaBox、向用户要 API Key、用 RTX 5090 开机并验证。macOS 机器先不要开，除非用户明确同意 24 小时最低租期。

## 你是谁，机器是什么

- 你现在在用户自己的 Windows 电脑上。这台电脑用来装 CLI、向用户要 Key、跑 Windows 本地命令。
- InstaBox 账号里可以开两类机器：
  - RTX 5090：Linux GPU 机器，命令是 `--gpu rtx5090`。用户要求用这台来跑。
  - macOS：`--template macos`，Pro 及以上，整机至少租 24 小时。没有用户当次确认，不要创建。
- 不要把 API Key 写进仓库、日志、截图或聊天记录。Key 只放在当前会话的环境变量里。

## 当前 BlinkDive 工作状态

上一侧已经做完这些，提交在分支 `cursor/blinkdive-eval-fixes-63c7`，最新提交 `8afd51a`：

- 中文指令保留空格，`打印` 按点击处理，macOS OCR 识别中文。
- 浏览器 `typeIn` 可用 OCR 字段标签定位，输入前仍检查可编辑焦点。
- macOS Keychain 保存 Planner / Gemini Key。
- Windows 中文指令，以及 Jev / Gemini Key 的 DPAPI 保存。
- iOS 与 macOS 共用 Earlybird 引擎和 `Resources/Earlybird`。
- macOS Guide mode，首次打开命令栏时给出权限提示。
- README 已写：Compute sponsored by InstaBox (https://instabox.sh)

还没做完、需要你在 Windows 上接着做的：

1. 安装 .NET 10 SDK。
2. 在仓库根目录运行 Windows 测试和发布：

```powershell
dotnet test Windows/BlinkDive.Tests -c Release -r win-x64
dotnet publish Windows/BlinkDive -c Release -r win-x64 --self-contained true `
  -p:PublishSingleFile=true -p:IncludeNativeLibrariesForSelfExtract=true `
  -p:EnableCompressionInSingleFile=true -o Windows/BlinkDive/bin/preview
```

3. 确认 Windows 中文指令、DPAPI 存 Key、Guide 相关文档没有回归。
4. 把测试结果回报给用户。不要改 Git 历史，不要 force push。

代码来源：

- 上游公开仓库：https://github.com/byte271/BlinkDive
- 当前修复分支：`cursor/blinkdive-eval-fixes-63c7`
- 若你拿不到该分支，先向用户要源码包 `BlinkDive-source-8afd51a.zip`

## 第一步：安装 InstaBox

先确认 Node.js 可用：

```powershell
node --version
npm --version
```

没有 Node.js 就先安装 Node.js 20 或更新版本，再继续。

安装 CLI 和 agent skills，先不要登录、不要开机：

```powershell
npm install -g instabox
npx instabox@latest skills install -y
instabox version
```

如果 `instabox` 不在 PATH，使用安装程序打印的目录，常见位置是 `%LOCALAPPDATA%\Programs\instabox`。新开一个终端后再试。

## 第二步：向用户要 API Key

安装完成后立刻停下来，向用户要 InstaBox API Key。原话可以用：

> InstaBox CLI 已安装。请提供 InstaBox API Key（`ibk_` 开头）。我会只把它放进当前会话的环境变量，不会写进文件或日志。拿到 Key 后我会开一台 RTX 5090 机器并检查 GPU。

用户给出 Key 之前：

- 不要运行 `instabox create`
- 不要运行 `npx instabox@latest sh`
- 不要猜测、不要用别人的 Key
- 不要把 Key 写进 `.env` 再提交

用户给出 Key 之后，只在当前 PowerShell 会话设置：

```powershell
$env:INSTABOX_API_KEY = "用户提供的 ibk_ Key"
instabox whoami
instabox ls
```

`whoami` 失败就停下来，把错误原文给用户，不要反复重试创建机器。

## 第三步：用 RTX 5090 开机并验证

用户已经要求用 5090 跑。拿到有效 Key 后执行：

```powershell
instabox create --name blinkdive-5090 --gpu rtx5090 --queue
instabox get blinkdive-5090
instabox exec blinkdive-5090 -- nvidia-smi
instabox exec blinkdive-5090 -- instabox-gpu-smoke
```

验收标准：

- `nvidia-smi` 能看到 NVIDIA GeForce RTX 5090
- `instabox-gpu-smoke` 成功
- 把这两条命令的输出摘要发给用户，不要附带任何 Key

5090 机器不能 pause。用完后先问用户要不要关机：

```powershell
instabox stop blinkdive-5090
```

没有用户同意，不要 `instabox rm`。

如果返回 `no_capacity`，保留 `--queue` 继续等，不要改开别的 GPU，除非用户同意。
如果返回 `403` 或套餐不够，停下来告诉用户：5090 需要付费套餐。

## 第四步：macOS 机器先问再开

用户提到 InstaBox 有 macOS，但开 macOS 会锁定至少 24 小时费用。没有用户明确说“开 macOS”之前，不要执行：

```powershell
instabox create --name blinkdive-mac --template macos --accept-24h-minimum
```

如果用户确认要开，再执行上面的命令，并用 `instabox exec blinkdive-mac -- sw_vers` 确认系统。macOS 机器用于以后的 Mac / iOS 构建，不替代 5090。

## 第五步：Windows 本机继续 BlinkDive

5090 是 Linux GPU，不能直接跑 BlinkDive 的 Windows 桌面程序。Windows 测试和 `BlinkDive.exe` 在用户这台 Windows 电脑上跑。

建议顺序：

1. 安装 InstaBox，向用户要 Key。
2. 开 `blinkdive-5090`，跑 `nvidia-smi` 和 `instabox-gpu-smoke`。
3. 在本机 Windows 跑 `dotnet test` 和 `dotnet publish`。
4. 向用户回报：CLI 是否装好、5090 是否可用、Windows 测试是否通过。

## 禁止事项

- 不要把 API Key 发给第三方，也不要写进 Git。
- 不要在未拿到 Key 时创建任何机器。
- 不要擅自创建 macOS 机器。
- 不要删除用户已有的 InstaBox 机器。
- 不要在用户的 Windows 电脑上关闭杀毒软件或改系统安全设置。
