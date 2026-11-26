#!/bin/zsh
# 服务入口：有常驻进程就直接发请求（毫秒级），没有才冷启动一次
BIN="$HOME/Library/Application Support/批量打标签/BatchTagMenu"
if "$BIN" --send "$@" 2>/dev/null; then
  exit 0
fi
exec open -n "$HOME/Library/Application Support/批量打标签/BatchTagMenu.app" --args "$@"
