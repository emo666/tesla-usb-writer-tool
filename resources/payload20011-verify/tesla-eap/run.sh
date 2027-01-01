#!/bin/sh
# verify-root — 200.11 N-2 方案：仅验证 root 是否成功，不安装任何东西
LOG=/home/tesla/root-verify.log
{
  echo "=== root verify $(date) ==="
  id -u
  touch /home/tesla/.root-verified 2>/dev/null && echo MARKER_OK
  echo "=== verify done ==="
} >> "$LOG" 2>&1
