#!/bin/bash
# Optional Mac entry point. Install the matching source build via Xcode.
# Do not read Apple account credentials or existing device pairing records.
set -euo pipefail
base="$(cd "$(dirname "$0")" && pwd)"
if [[ -f "$base/BlinkDive/scripts/ios-install.sh" ]]; then
  cd "$base/BlinkDive"
else
  cd "$base/.."
fi
if [[ "$(uname -s)" != Darwin ]]; then
  echo "请在安装了 Xcode 26 或更新版本的 Mac 上运行。" >&2
  exit 1
fi
if ! xcodebuild -version || ! xcrun -f devicectl >/dev/null; then
  echo "请安装完整版 Xcode，在 Xcode 设置中选择命令行工具，并登录自己的开发者账户。" >&2
  exit 1
fi
if ! command -v rustup >/dev/null || ! cargo --version; then
  echo "请先从 https://rustup.rs 安装 Rust，重新打开终端后再运行此脚本。" >&2
  exit 1
fi
echo "请用 USB 连接并解锁一台 iPhone，在 Xcode 等待设备准备完成。"
read -r -p "准备好后按回车检测设备。 " ready
udid="$(xcrun xcdevice list --timeout 8 | python3 -c '
import json,sys
devices = [d for d in json.load(sys.stdin) if
           d.get("simulator") is False and d.get("available") is True and
           d.get("platform") == "com.apple.platform.iphoneos" and
           d.get("interface") == "usb" and d.get("modelCode","").startswith("iPhone")]
if len(devices) != 1:
    sys.exit("未找到唯一可用的 USB iPhone。请检查 USB、信任、开发者模式和 Xcode 设备窗口。")
print(devices[0]["identifier"])')"
printf '已检测到一台 iPhone，设备标识末四位为 %s。\n' "${udid: -4}"
echo "此操作会通过本机 Xcode 账户创建或更新开发签名，从源码构建并安装主应用和执行器。"
echo "首次构建需要联网下载依赖。只输入 Apple 开发者团队 ID，不输入密码或验证码。"
read -r -p "十位 Team ID（直接回车取消） " team
if [[ -z "$team" ]]; then echo "已取消。"; exit 0; fi
read -r -p "核对设备后输入 YES 开始安装。 " approval
if [[ "$approval" != YES ]]; then echo "已取消。"; exit 0; fi
bash scripts/ios-install.sh "$team" "$udid"
echo "已有本机的配对文件时，直接打开 BlinkDive → 手机任务 → 控制环境。"
read -r -p "如需新建配对，请输入 PAIR，其他输入退出。 " next
if [[ "$next" == PAIR ]]; then
  cargo run --release --locked --manifest-path iOS/DeviceSetup/Cargo.toml
fi
