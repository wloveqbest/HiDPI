#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [ "$(uname -s)" != Darwin ]; then
  echo "请将整个文件夹复制到 M1 Mac 上运行。"
  exit 1
fi
if ! /usr/bin/xcrun --find swiftc >/dev/null 2>&1; then
  echo "需要 Apple 开发者命令行工具。请在终端执行 xcode-select --install，安装后再打开此文件。"
  exit 1
fi
echo "正在本机编译 HiDPI。首次启动将保留当前显示设置。"
/bin/bash scripts/build-app.sh --app-only
echo "已生成 $PWD/dist/HiDPI.app"
open -R "$PWD/dist/HiDPI.app"
open "$PWD/dist/HiDPI.app" --args --preserve-current
