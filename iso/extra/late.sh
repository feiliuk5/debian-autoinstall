#!/bin/sh
# 运行时机：d-i late_command（系统已写入目标盘，安装器环境里执行）。
# 步骤：复制 overlay 与离线安装目录 → 在目标系统 chroot 里跑 post.sh → 成功则返回 0（安装器随后按 preseed 自动关机）。
# 失败时不返回、不自动关机：把原因（含 post.sh 日志最后几行）写进原因文件，交给 stop-screen.sh 显示并停住。

STOP_FILE=/tmp/autoinstall-stop.txt
POST_LOG=/target/tmp/autoinstall-post.log
HERE=$(dirname "$0")

stop() {
  {
    printf '%s\n' "$1"
    [ -n "${2:-}" ] && printf '%s\n' "$2"
  } > "$STOP_FILE"
  sh "$HERE/stop-screen.sh" "$STOP_FILE" "Installation failed"
  while :; do sleep 3600; done
}

# 1) 把 overlay 与 /opt/autoinstall（离线池、脚本、flags 等）放进目标系统
cp -a /cdrom/extra/overlay/. /target/ || stop \
  "Copying the configuration overlay to /target failed. The target disk may be full or damaged." ""

mkdir -p /target/opt/autoinstall || stop \
  "Cannot create /target/opt/autoinstall. The target disk may be full or damaged." ""
cp -a /cdrom/extra/. /target/opt/autoinstall/ || stop \
  "Copying the offline install files to /target/opt/autoinstall failed. The target disk may be full." ""

ls /sys/class/net 2>/dev/null | grep -v -E '^(lo$|tailscale|docker|veth|br-|wg|tun|dummy)' | head -n1 > /target/opt/autoinstall/nic || true

# 2) 在 chroot 里跑 post.sh（输出落到目标盘 /tmp，失败时取最后几行显示）
if in-target sh -c 'sh /opt/autoinstall/post.sh > /tmp/autoinstall-post.log 2>&1'; then
  exit 0
fi

TAIL=$(tail -n 10 "$POST_LOG" 2>/dev/null | tr -cd '\11\12\40-\176' | cut -c1-160 2>/dev/null)
{
  echo "Post-install configuration failed: post.sh exited with an error, so some packages or settings were not applied."
  echo "This usually means a package is missing or broken in the offline pool, or the target disk is full."
  echo
  echo "Last lines of /tmp/autoinstall-post.log:"
  if [ -n "$TAIL" ]; then
    printf '%s\n' "$TAIL"
  else
    echo "(log is empty or unreadable)"
  fi
  echo
  echo "The base system has been written to the disk, but setup is incomplete. Fix the cause, rebuild the ISO and install again."
} > "$STOP_FILE"

sh "$HERE/stop-screen.sh" "$STOP_FILE" "Installation failed"
while :; do sleep 3600; done
