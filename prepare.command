#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
export PATH="/opt/homebrew/bin:/usr/local/bin:$HOME/.local/bin:$PATH"
echo '模型将放入 ~/Library/Application Support/IndexTTSMac/Models/standard'
echo '请保留至少 12 GB。优先只读使用 YZY 同源辅助权重，缺失时从 Hugging Face 获取。'
echo '准备工具使用 Python 3，仅缺少转换文件时需要 uv。中断可再次运行，校验错误请按提示移走损坏文件。'
python3 -B prepare.py "$@"
echo '准备完成，请返回应用，点击「默认目录」执行校验。'
