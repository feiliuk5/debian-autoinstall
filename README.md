# debian-autoinstall

在 GitHub Actions 里把 **Debian 13（trixie）或 Debian 12（bookworm）** 官方 netinst ISO 改造成**离线无人值守安装盘**：
插 U 盘 → UEFI 或 BIOS 启动（自动识别）→ 全自动分区装系统 + 装软件 + 写配置 → **自动关机** → 拔 U 盘 → 开机直接进新系统。

## 前提与保证（不符合就会中止，不会乱写盘）

- 启动方式**自动跟随**：UEFI 启动就装 UEFI（GPT + ESP），BIOS/Legacy 启动就装 BIOS（MBR），无需配置；
- **自动排除启动介质**：正在运行安装器的那个 U 盘/光驱所在的整块盘会被自动排除，绝不当成安装目标；
- 排除启动盘后，**候选硬盘必须恰好 1 块**（主板硬盘、USB 硬盘都算候选；0 块或多于 1 块都直接拒绝并列出清单）；
- 目标盘上**没有已有分区/文件系统**（旧系统、旧数据盘等，有则拒绝，防止误清）。确需清空重装，把 profile 的 `ALLOW_REINSTALL=1` 后重新构建；
- 校验放在 `partman/early_command`（分区器启动前、任何写盘之前），不通过就**不写盘、不自动关机**：用安装器对话框把原因显示在屏幕上并一直停住（按回车只会重新显示），由用户看完后自己关闭电源；
- 安装后配置（`post.sh`）失败同样会停住并显示原因和日志最后几行，不再继续走「装完自动关机」；
- 屏幕提示统一用英文：文本安装器（newt）的控制台字体没有中文字形，中文会变成乱码方块；中文详情写在安装环境的 `/var/log/autoinstall-*.log`。

## 目录结构

```
config/build.env                 全局配置：版本→suite 映射、Debian 镜像地址、国内镜像站
profiles/<name>/profile.env      机器参数：DEBIAN_RELEASE(12/13)、主机名/用户/开关/第三方软件开关
profiles/<name>/packages.list    额外包清单（每行一个包）
profiles/<name>/overlay/         直接覆盖到目标系统 / 的配置树（dotfiles、systemd unit、配置）
preseed/preseed.cfg.tmpl         preseed 模板（占位符由脚本渲染）
iso/extra/guard.sh               写盘前保险校验（不通过则调用 stop-screen.sh 显示原因并停住，不自动关机）
iso/extra/late.sh                late_command 入口：复制 overlay/离线池、chroot 里跑 post.sh，失败则显示原因并停住
iso/extra/stop-screen.sh         用安装器对话框常驻显示停止原因（英文），按回车重显，永不自动关机
iso/extra/post.sh                安装后 chroot 里执行：装包、写配置、清场
scripts/*.sh                     构建脚本（组装 / 建池 / 拉第三方 / 校验池 / 打包 / 发布 / 冒烟测试）
.github/workflows/build.yml      构建流水线（构建 → QEMU 冒烟测试 → 发布）
.github/workflows/smoke-qemu.yml 手动对任意 Release tag 跑 QEMU 冒烟测试
docs/VMWARE-TEST.md              VMware Workstation 实测步骤与常见问题
```

## 构建

GitHub → Actions → `build-iso` → Run workflow：

| 输入 | 说明 |
|---|---|
| `profile` | `profiles/` 下的目录名，默认 `base`；目标 Debian 版本（`DEBIAN_RELEASE=12/13`）写在这个 profile 的 `profile.env` 里 |
| `extra_packages` | 本次构建临时追加的包（空格或逗号分隔） |
| `publish` | 是否发布到 Release |
| `smoke` | 发布前先用 QEMU 做两遍无人值守安装测试（UEFI + BIOS，各：无网络/空盘/装完自动关机 + 磁盘内容校验），默认开；都通过才会发布 |

推送 `v*` 标签也会触发构建（用 `base` profile）。
产物在 Release：`*.iso`、`*.iso.sha256`、`BUILDINFO.txt`（含基础 ISO 版本、包清单、第三方版本、大小，以及 `config:` 段的本次定制配置：Debian 版本/suite、启动方式 auto、选盘规则、主机名/用户/语言/时区、frp/tailscale/headscale 开关、保留离线池、允许重装、sudo 免密、追加安装包）。

流水线里的强校验：

1. **离线池自洽**：在 `debian:bookworm` / `debian:trixie`（按所选版本）容器里用 `debootstrap` 造出与安装器一致的 base，**只挂离线池**做 `apt-get install -s`，依赖缺失/包名不对直接失败；
2. **QEMU 冒烟安装**（`scripts/smoke-qemu.sh`，UEFI 与 BIOS 各跑一次）：一块 20G 空盘 + ISO 当光驱 + 用户态网络，全程不按键，等安装器自己关机；然后挂载虚拟盘逐项断言（UEFI：ESP 里的 shim/grub；BIOS：MBR 签名 + grub-pc；以及主机名/用户/密码、包清单逐个在 dpkg status、服务 enable、源文件、overlay、`/opt/autoinstall` 已清理等）。失败会保留最后几屏截图并上传 artifact。
3. **产物自检**：从重打包后的 ISO 提取 preseed/GRUB/isolinux 配置/离线池并核对数量与参数，并确认 El Torito 同时含 UEFI 与 BIOS 引导条目。

对已有 Release 重跑冒烟：Actions → `smoke-qemu` → 填 Release tag。

## Debian 12 / 13 系统版本

`profile.env` 里的 `DEBIAN_RELEASE` 决定目标系统（默认 `13`）：

- `13` → trixie（cdimage `current` 目录的最新 13.x netinst）
- `12` → bookworm（cdimage `archive` 目录的最新 12.x netinst）

离线池容器、Debian 镜像源、Tailscale 源（`dists/${SUITE}`）、目标系统的 APT 源都会跟着切到对应版本。插件里对应「系统版本：Debian 13 / Debian 12」单选项。

## 启动方式（UEFI / BIOS 自动）

- ISO 同时保留 **UEFI（GRUB）** 与 **BIOS（isolinux）** 两套引导，并把两边都改成无菜单直接自动安装；插入 U 盘后固件启动菜单里选哪种启动项都可以。
- 安装器检测当前启动方式：UEFI → GPT + ESP + grub-efi；BIOS → MBR + grub-pc，无需任何配置。

## 新增一台机器 / 新增一个 profile

```bash
cp -r profiles/base profiles/work-01
# 改 profiles/work-01/profile.env 的 HOSTNAME / USERNAME / 开关
# 按需改 packages.list、overlay/ 里的配置
git add profiles/work-01 && git commit -m "add work-01" && git push
# Actions → build-iso → profile 填 work-01
```

只想临时多装几个包：不用建 profile，`extra_packages` 填上即可（只填 Debian 包名，多个用空格或逗号分隔）。
注意：`frp` / `tailscale` / `headscale` 由 `profile.env` 的开关控制（来自第三方源，不在 Debian 镜像里），
`task-ssh-server` 等任务包由脚本自动加入——这些名字填进 `extra_packages` 会被忽略并打印提示（不会让构建失败）；
重复填已在清单里的普通包（如 `fail2ban`、`curl`）会自动去重，没有影响。

## 默认 profile（base）装了什么

- **任务包**：`standard`（池里所有 `Priority: standard` 的包）+ `task-ssh-server`
- **额外包**：见 `profiles/base/packages.list`（常用工具 + `fail2ban` + iptables/nftables）
- **第三方**（`profile.env` 开关）：
  - `tailscale`：从官方 Debian 仓库下载当前最新 amd64 deb 进池，附带 keyring 与联网后的 apt 源；
  - `headscale`：GitHub 最新 release 的 `linux_amd64.deb` 进池；
  - `frp`：GitHub 最新 release 的 `linux_amd64.tar.gz` 解出 `frpc/frps` 装到 `/usr/local/bin`，systemd unit 在 `/etc/systemd/system/frpc|frps.service`（**默认不启动**，配好 `/etc/frp/frpc.toml` 后 `systemctl enable --now frpc`）。
- 完成后系统里的 APT 源写成清华镜像（`/etc/apt/sources.list.d/debian.sources`），接网即可 `apt update`。

## sudo 免密（可选）

`profiles/base/profile.env` 里的 `SUDO_NOPASSWD=0`，改成 `1` 后重新构建（或在插件里勾选「sudo 免密」），装机会给普通用户写入 `/etc/sudoers.d/90-linux-helper`：

```
<USERNAME> ALL=(ALL:ALL) NOPASSWD: ALL
```

权限 0440，并用 `visudo -cf` 语法校验（校验失败自动撤销）。装好后普通用户执行 `sudo` 不再需要密码（`sudo -n true` 直接成功），与线条电脑助手 Linux 助手插件的「一键配置 root 免密」效果一致、文件同名；`ssh root@<IP>` 仍不可用，root 密码登录保持关闭。

## 现场使用

1. Release 下载 `.iso`，校验：`sha256sum -c xxx.iso.sha256`
2. 用 **dd 模式** 写 U 盘（Rufus 选 DD / `dd if=xxx.iso of=/dev/sdX bs=4M status=progress` / balenaEtcher）；**不要**用 UltraISO 之类重新封装
3. 目标机插 U 盘 → 开机 → 固件启动菜单选 U 盘（UEFI 或 Legacy/BIOS 启动项都行；只要电脑除此之外只有一块要装系统的硬盘）
4. 无需操作；装完自动关机
5. **拔掉 U 盘**再开机 → 从硬盘进入新系统
6. 控制台登录（默认用户/口令见 `profile.env`），第一时间 `passwd` 改密码；`tailscale up` 登录

## 测试

- 本地/真机 VMware：见 [docs/VMWARE-TEST.md](docs/VMWARE-TEST.md)
- CI 冒烟：`build-iso` 默认开启 `smoke`；或手动跑 `smoke-qemu` workflow 指定 tag
- 预期第一次完整测试：GRUB 2 秒自动进安装器 → 零交互 → 自动关机 → 拔 ISO 开机出现 `debian login:`

## 排障

- 被 guard 拒绝（盘上有旧系统 / 候选盘不是恰好 1 块）：屏幕弹出英文原因对话框并停住，**不会自动关机**；看完原因直接手动关闭电源（真机按电源键，虚拟机选「关闭电源」）即可，按回车只是再看一遍。安装器日志 `Alt+F4`，guard 日志 `/var/log/autoinstall-guard.log`，停止原因副本 `/var/log/autoinstall-stop.log`
- `late_command` / `post.sh` 失败：屏幕弹出英文对话框，列出失败原因和 `post.sh` 日志最后几行，停住不关机；详细日志在目标盘 `/tmp/autoinstall-post.log`；`Alt+F2` 可进 shell 查看 `/target/var/log/...` 或 `/target/opt/autoinstall`
- 想装完保留离线池（离线补装软件用）：profile 里 `KEEP_POOL=1`，装完在 `/opt/autoinstall/pool`，本地源已写好
- **网络策略**：安装器会尝试对有线网卡 DHCP；没有网线/没有 DHCP 时自动跳过并继续离线安装（全程零交互）。无论哪种情况，装出来的系统都会把检测到的有线网卡写成 `allow-hotplug + dhcp`（`/etc/network/interfaces`），开机插线即可联网。安装过程本身绝不联网升级（apt 源、安全更新、NTP 均关闭），装完后联网用的清华源已写好
- 镜像体积：Release 单附件上限 2 GiB；超了会在上传时报错，需精简 `packages.list` 或另行分发

## 注意

- 仓库公开，`profile.env` 里的默认口令是明文（构建时转成 `/etc/shadow` 用的 hash），**装完必须改密码**
- 仅支持 amd64；UEFI 与 BIOS/Legacy 自动识别；除启动盘外仅允许 1 块候选硬盘
- 没有桌面环境，登录后是 tty；远程用 SSH
