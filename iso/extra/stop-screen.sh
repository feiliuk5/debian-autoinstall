#!/bin/sh
# 运行时机：安装器里任何「必须停止安装」的时刻（guard.sh 校验不通过、late 阶段 post.sh 失败等）。
# 作用：把原因用安装器自己的对话框（debconf）显示在屏幕上，并永远停在这里：
#   - 不会被进度条动画刷掉；
#   - 不自动关机，由用户看完原因后自己关闭电源；
#   - 按回车只是重新弹出提示（防止误以为按掉提示就会继续安装）。
#
# 用法：sh /cdrom/extra/stop-screen.sh [原因文件] [标题]
#   原因文件：每行一条英文原因，默认 /tmp/autoinstall-stop.txt
#   标题：对话框顶部标题，默认 Installation stopped
#
# 注意：本镜像用的是文本安装器（newt），VGA/文本控制台字体没有中文字形，
# 中文写进对话框会变成乱码方块，所以屏幕提示一律用英文；中文细节写在各脚本自己的日志里。

REASON_FILE="${1:-/tmp/autoinstall-stop.txt}"
TITLE="${2:-Installation stopped}"
TPL=/tmp/autoinstall-stop.templates

[ -s "$REASON_FILE" ] || printf '%s\n' "Unknown error (no reason was recorded)." > "$REASON_FILE"

# 留一份完整记录，便于 Alt+F4 或串口排查
cp "$REASON_FILE" /var/log/autoinstall-stop.log 2>/dev/null || true
logger -t autoinstall "STOPPED: $(tr '\n' ' ' < "$REASON_FILE")" 2>/dev/null || true

# 生成 debconf 模板：短描述=标题，长描述=原因 + 固定的底部说明
# 模板格式要点（cdebconf 的 remove_newlines）：续行以空格开头；单空格开头会与上一行拼成同一段，
# 两个空格开头才会保留换行（显示成单独一行）；空行写成 " ." 表示分段。
{
  echo "Template: autoinstall/stopped"
  echo "Type: note"
  echo "Description: $TITLE"
  while IFS= read -r line || [ -n "$line" ]; do
    if [ -z "$line" ]; then
      echo " ."
    else
      printf '  %s\n' "$line"
    fi
  done < "$REASON_FILE"
  echo " ."
  echo "  The installer is stopped here and will NOT power off automatically."
  echo "  Read the reason above. Fix it, then reboot to install again."
  echo "  To shut down, press the power button or power off the virtual machine."
  echo "  Press Enter to show this message again."
} > "$TPL"

show_forever() {
  # 在 d-i 里复用安装器的 newt 对话框（rc 里的 debconf 协议通过 fd3/stdin 继承进来）
  if [ -n "${DEBIAN_HAS_FRONTEND:-}" ] && [ -n "${DEBCONF_REDIR:-}" ] && [ -r /usr/share/debconf/confmodule ]; then
    . /usr/share/debconf/confmodule
    db_x_loadtemplatefile "$TPL" autoinstall >/dev/null 2>&1 || true
    while :; do
      db_reset autoinstall/stopped >/dev/null 2>&1 || true
      db_input critical autoinstall/stopped >/dev/null 2>&1 || true
      db_go >/dev/null 2>&1 || true
      sleep 1
    done
  fi

  # 兜底（不在安装器里时）：直接写到 tty1 并停住
  if [ -w /dev/tty1 ]; then
    printf '\033[2J\033[H' > /dev/tty1 2>/dev/null || true
    {
      echo "==== $TITLE ===="
      echo
      cat "$REASON_FILE"
      echo
      echo "The installer is stopped here and will NOT power off automatically."
      echo "To shut down, press the power button or power off the virtual machine."
    } > /dev/tty1 2>/dev/null || true
  fi
  while :; do sleep 3600; done
}

show_forever
