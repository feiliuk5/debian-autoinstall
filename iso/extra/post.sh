#!/bin/sh
# 运行时机：d-i late_command，在已安装系统的 chroot 内执行（in-target sh /opt/autoinstall/post.sh）。
# 目标：用 ISO 内自带的离线 deb 池安装全部软件、写入习惯配置、写好未来联网用的国内源。
set -eu
export DEBIAN_FRONTEND=noninteractive

A=/opt/autoinstall
log() { echo "[post] $*"; }

. "$A/flags"

# 0) chroot 里不要让维护脚本真的去启动/重启服务（否则 invoke-rc.d 可能失败把 apt 带崩）
POLICY_ADDED=0
if [ ! -e /usr/sbin/policy-rc.d ]; then
  printf '#!/bin/sh\nexit 101\n' > /usr/sbin/policy-rc.d
  chmod 0755 /usr/sbin/policy-rc.d
  POLICY_ADDED=1
fi
cleanup_policy() { [ "$POLICY_ADDED" = "1" ] && rm -f /usr/sbin/policy-rc.d || true; }
trap cleanup_policy EXIT

# 1) 只挂本地离线源
rm -f /etc/apt/sources.list
rm -f /etc/apt/sources.list.d/debian.sources /etc/apt/sources.list.d/offline.list
mkdir -p /etc/apt/sources.list.d
echo "deb [trusted=yes] file:$A/pool ./" > /etc/apt/sources.list.d/offline.list
apt-get update -qq

# 2) 安装：任务包 + 第三方 + 用户清单（全部来自离线池）
PKGS="$(tr '\n' ' ' < "$A/chroot-packages")"
# Debian 没有 task-standard 元包：standard 任务 = 池里所有 Priority: standard 的包
STANDARD="$(apt-cache dumpavail | awk -v RS="" '{p="";a="";pr=""; for(i=1;i<=NF;i++){ if($i=="Package:") p=$(i+1); else if($i=="Architecture:") a=$(i+1); else if($i=="Priority:") pr=$(i+1)} if(pr=="standard" && (a=="amd64"||a=="all")) print p}' | sort -u | tr '\n' ' ')"
log "installing standard=$(echo $STANDARD | wc -w) + requested=$(echo $PKGS | wc -w)"
apt-get install -y \
  -o Dpkg::Options::=--force-confdef -o Dpkg::Options::=--force-confold \
  $STANDARD $PKGS

# 3) 主机名
echo "$HOSTNAME" > /etc/hostname
if grep -q '^127\.0\.1\.1' /etc/hosts; then
  sed -i "s/^127\.0\.1\.1.*/127.0.1.1 $HOSTNAME/" /etc/hosts
else
  echo "127.0.1.1 $HOSTNAME" >> /etc/hosts
fi

# 3.5) 有线网络：无论安装时是否有网线/有 DHCP，都把检测到的有线网卡写成 DHCP 自适应。
#      allow-hotplug：开机时有线则自动 DHCP，没插线不拖慢启动；插上即可联网。
NIC="$(cat "$A/nic" 2>/dev/null | head -n1 || true)"
if [ -z "$NIC" ] && [ -d /sys/class/net ]; then
  NIC=$(ls /sys/class/net 2>/dev/null | grep -v -E '^(lo$|tailscale|docker|veth|br-|wg|tun|dummy)' | head -n1 || true)
fi
if [ -n "$NIC" ]; then
  cat > /etc/network/interfaces <<EOF
auto lo
iface lo inet loopback

# 由 debian-autoinstall 生成：有线网卡 DHCP 自适应
allow-hotplug $NIC
iface $NIC inet dhcp
EOF
  log "wired NIC '$NIC' -> allow-hotplug + dhcp"
else
  log "警告：未检测到有线网卡，/etc/network/interfaces 只保留 loopback"
  printf 'auto lo\niface lo inet loopback\n' > /etc/network/interfaces
fi

# 4) 语言环境
if [ -f /etc/locale.gen ] && command -v locale-gen >/dev/null 2>&1; then
  sed -i "s/^# *${LOCALE}[[:space:]]/${LOCALE} /" /etc/locale.gen
  locale-gen
  update-locale LANG="$LOCALE"
else
  log "警告：locale.gen / locale-gen 不可用，跳过 $LOCALE 生成"
fi

# 5) 用户加入 sudo 组（安装器阶段 sudo 还没装，补上）
if getent group sudo >/dev/null 2>&1; then
  usermod -aG sudo "$USERNAME" || true
fi
usermod -aG adm "$USERNAME" || true

# 5.5) 可选：root SSH 公钥免密登录（profile.env 的 ROOT_SSH_PUBKEY 非空时由 assemble 写入）
if [ "${ROOT_SSH_KEYLOGIN:-0}" = "1" ] && [ -s "$A/root_authorized_keys" ]; then
  install -d -m 0700 /root/.ssh
  install -m 0600 "$A/root_authorized_keys" /root/.ssh/authorized_keys
  chown -R root:root /root/.ssh
  # root 的密码字段设为 '*'：不能用密码登录，但不会被 sshd 当成锁定账户而拒绝公钥
  usermod -p '*' root 2>/dev/null || true
  install -d -m 0755 /etc/ssh/sshd_config.d
  cat > /etc/ssh/sshd_config.d/10-root-key-login.conf <<'SSHEOF'
# 由 debian-autoinstall 生成：root 仅允许 SSH 密钥免密登录，禁止密码登录
PermitRootLogin prohibit-password
PubkeyAuthentication yes
SSHEOF
  # 老式 sshd_config 若没有 Include 指令，补在文件最前面（drop-in 才生效）
  if [ -f /etc/ssh/sshd_config ] && ! grep -q '^[[:space:]]*Include[[:space:]]\+/etc/ssh/sshd_config\.d/' /etc/ssh/sshd_config; then
    sed -i '1i Include /etc/ssh/sshd_config.d/*.conf' /etc/ssh/sshd_config
  fi
  log "root SSH 公钥免密已启用：/root/.ssh/authorized_keys ($(wc -l < /root/.ssh/authorized_keys) 个公钥)"
fi

# 6) frp 二进制（上游只提供 tar.gz，不进 deb 池）
if [ "${FRP:-0}" = "1" ] && [ -f "$A/thirdparty/frp/frpc" ]; then
  install -m 0755 "$A/thirdparty/frp/frpc" /usr/local/bin/frpc
  install -m 0755 "$A/thirdparty/frp/frps" /usr/local/bin/frps
  log "frp installed: /usr/local/bin/frpc /usr/local/bin/frps"
fi

# 7) tailscale：补上官方仓库 keyring 与联网后用的 apt 源
if [ "${TAILSCALE:-0}" = "1" ] && [ -f "$A/thirdparty/tailscale/tailscale-archive-keyring.gpg" ]; then
  install -D -m 0644 "$A/thirdparty/tailscale/tailscale-archive-keyring.gpg" /usr/share/keyrings/tailscale-archive-keyring.gpg
  cat > /etc/apt/sources.list.d/tailscale.sources <<EOF
Types: deb
URIs: https://pkgs.tailscale.com/stable/debian
Suites: ${SUITE}
Components: main
Signed-By: /usr/share/keyrings/tailscale-archive-keyring.gpg
EOF
fi

# 8) 之后系统联网用的 Debian 国内源（离线安装阶段不访问）
cat > /etc/apt/sources.list.d/debian.sources <<EOF
Types: deb
URIs: ${CN_MIRROR_DEBIAN}
Suites: ${SUITE} ${SUITE}-updates
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg

Types: deb
URIs: ${CN_MIRROR_SECURITY}
Suites: ${SUITE}-security
Components: main contrib non-free non-free-firmware
Signed-By: /usr/share/keyrings/debian-archive-keyring.gpg
EOF

# 9) 启用服务（chroot 内只 enable，首次开机才真正运行）
systemctl enable ssh >/dev/null 2>&1 || true
systemctl enable fail2ban >/dev/null 2>&1 || true
[ "${TAILSCALE:-0}" = "1" ] && { systemctl enable tailscaled >/dev/null 2>&1 || true; } || true
[ "${HEADSCALE:-0}" = "1" ] && { systemctl enable headscale >/dev/null 2>&1 || true; } || true
if [ -f /etc/frp/frpc.toml ]; then
  systemctl enable frpc >/dev/null 2>&1 || true
fi
if [ -f /etc/frp/frps.toml ]; then
  systemctl enable frps >/dev/null 2>&1 || true
fi

# 10) 收尾：移除离线源；按 KEEP_POOL 决定保留或删除离线池
rm -f /etc/apt/sources.list.d/offline.list
if [ "${KEEP_POOL:-0}" = "1" ]; then
  echo "deb [trusted=yes] file:$A/pool ./" > /etc/apt/sources.list.d/offline.list
  log "离线池已保留：$A/pool"
else
  rm -rf "$A"
fi
log "done"
