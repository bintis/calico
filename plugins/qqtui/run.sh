#!/bin/sh
# Dropdown window of the QQ plugin: run qqtui in the terminal.
# qqtui keeps QQ online after the window closes ("q" quits only the window).
if ! command -v qqtui >/dev/null 2>&1; then
  echo "qqtui 未安装。安装 qqtui 包后再打开。"
  echo "按 Enter 关闭窗口。"
  read -r _
  exit 1
fi
qqtui
code=$?
if [ "$code" -ne 0 ]; then
  echo
  echo "qqtui 已退出（代码 $code）。按 Enter 关闭窗口。"
  read -r _
fi
