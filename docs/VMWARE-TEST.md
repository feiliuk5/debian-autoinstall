# 用 VMware Workstation 测试安装镜像

> 这份镜像的实际测试环境与目标机器一致：**UEFI 启动 + 只有一块硬盘 + 装 U 盘/光驱 + 全程无网络**。
> VMware 里用「UEFI 固件 + 一块虚拟盘 + ISO 挂在 CD/DVD + 不要网络适配器」即可复现同一套流程；
> 虚拟光驱相当于实机的 U 盘，所以「装完后取消 ISO 再开机」等价于「关机拔 U 盘再开机」。

## 0. 准备

- 下载 ISO（Release 页）：`debian-13.8.0-amd64-netinst-autoinstall-base-r6.iso`，及同名 `.sha256`
- VMware Workstation Pro / Player（15.5 以上；17 对个人免费）。Windows 上如果开着 Hyper-V / 内核隔离，VMware 会走 Windows Hypervisor Platform，能运行但慢一些
- 磁盘剩余空间 ≥ 10 GB（虚拟盘按需增长）
- 核对校验值（PowerShell）：
  ```powershell
  Get-FileHash .\debian-13.8.0-amd64-netinst-autoinstall-base-r6.iso -Algorithm SHA256
  ```
  和 Release 页/`.sha256` 文件里的值比对

## 1. 新建虚拟机（关键选项别选错）

1. **新建虚拟机 → 自定义（高级）→ 下一步**
2. 硬件兼容性：默认即可
3. 安装客户机操作系统：**选「稍后安装操作系统」**
   （不要选「安装程序光盘映像文件」，否则 VMware 的 Easy Install 会接管并塞脚本）
4. 客户机操作系统：Linux → Debian 12.x / 其他 Linux 5.x 64 位（版本只是标签，不影响）
5. 位置：空间充足的分区
6. 处理器：2 核以上（4 核更快）；内存：**3072 MB**（最少 2048）
7. 网络类型：**不使用网络连接**（更贴近离线目标；选 NAT 也能跑，preseed 里已关掉联网）
8. I/O 控制器 / 磁盘类型：保持默认（Debian 都有驱动）
9. 磁盘：**创建新虚拟磁盘 → 20 GB**，「将虚拟磁盘拆分成多个文件」随意；不要勾「立即分配所有空间」
10. 完成后不要急着开机，先改设置

## 2. 改虚拟机设置

选中虚拟机 → **编辑虚拟机设置**：

| 位置 | 设置 |
|---|---|
| **选项 → 高级** | 固件类型：**UEFI**。第一次测试先**不要**勾「启用安全引导」（跑通后再单独测 Secure Boot） |
| **CD/DVD (SATA)** | 勾 **启动时连接**；选 **使用 ISO 映像文件** → 选下载的 ISO |
| **网络适配器** | 可删除（或保持「不使用网络连接」） |
| **硬盘** | 确认只有一块 Hard Disk（默认就是一块） |
| 软盘 / 声卡 / USB | 可删可留，不影响 |

> 不要加第二块硬盘——那会被保险脚本按「内置盘数量为 2」拒绝，这是设计行为。

## 3. 第一次开机：应全程无人值守并自动关机

点「开启此虚拟机」。预期顺序：

1. 2 秒后 GRUB 自动选第一项，进入 Debian 文本安装器（`Install` / 蓝底灰字界面）
2. 自动：加载组件 → 分区硬盘 → 拷贝 base 系统 → 装 GRUB → 跑离线装包脚本
3. **不要点任何按键**（除非要验证出问题时按 Alt+F2/F4）
4. 最后虚拟机**自动关机**，VMware 显示「虚拟机已关闭电源」

预计耗时：正常机器 2–5 分钟；开了 Hyper-V/内核隔离的机器 5–15 分钟。

> 如果**不是自动关机**而是重启、或停在某个提问界面 → 记录最后一屏（或按 `Ctrl+G` 把鼠标给虚拟机后截图）：
> - 停在问题界面：按 `Alt+F4` 看日志，`Alt+F2` 进 shell，`tail -50 /var/log/syslog`；拍照/复制报错
> - 停在 "Installation complete"：说明关机参数没生效

## 4. 模拟「拔掉 U 盘再开机」

1. 确认虚拟机已关机
2. **编辑虚拟机设置 → CD/DVD**：取消勾选 **启动时连接**（或把 ISO 关掉）→ 确定
3. 再次「开启此虚拟机」

预期：几秒内出现 `debian login:`。

用默认账号登录：

- 用户名 `debian`，密码 `debian12345`
- 第一次登录后立刻 `passwd` 改密码（`/etc/issue` 也有提示）
- `sudo` 可用（用户已在 sudo 组）

装好后的自检命令：

```bash
cat /etc/os-release
hostname
ip -br a              # 无网络时应只有 lo
systemctl is-enabled ssh fail2ban
tailscale version
headscale version
frpc --version && frps --version
cat /etc/apt/sources.list.d/debian.sources
ls /etc/frp /etc/fail2ban
df -h
```

## 5. 可选：验证保险脚本（每个场景单独新建一台 VM 更干净）

| 场景 | 做法 | 预期 |
|---|---|---|
| 双盘拒绝 | 在步骤 2 额外加一块 20 GB 硬盘，用 ISO 启动 | 屏幕弹出英文对话框「Installation stopped」并列出两块候选盘 → 一直停住不关机，不写盘；手动关闭电源，按回车只会重新弹出对话框 |
| 已装系统拒绝重装 | 完成安装后，**不拔 ISO** 直接再次开机 | 弹出英文对话框：磁盘已有分区/文件系统（如 `/dev/sda1(ext4)`），默认拒绝清盘；停住不关机。勾选/设置 `ALLOW_REINSTALL=1` 重新打包后才可清盘 |
| BIOS 启动 | 固件类型改成 BIOS 再开机 | 自动按 BIOS 方式安装（MBR + grub-pc，无 ESP），同样零按键、装完自动关机 |
| Secure Boot | 固件类型 UEFI 且勾选「启用安全引导」后完整装一遍 | 应能正常装完（Debian 的 shim/grub 有微软签名） |

## 6. 常见问题

- **开机后进 UEFI Shell / Network boot / 安装器菜单**：检查固件类型是否 UEFI、CD/DVD 是否勾了「启动时连接」并选中 ISO
- **装完自己在重启后又进了安装器**：ISO 还连着，拔掉 CD（取消启动时连接）再开机即可；同时也能触发第 5 节的「已装系统拒绝」验证
- **VMware 报「VT-x 被禁用 / 嵌套虚拟化」**：进 BIOS 开启 VT-x；Windows 的 Hyper-V/内核隔离开启时 VMware 走 WHP，仍可运行
- **卡在某个问题界面**：这是 preseed 漏项的 bug，请按第 3 节的方法保留日志反馈
- **需要反复快速测**：在 GitHub Actions 里运行 `build-iso` 时默认会先跑同一套 QEMU 冒烟测试（`smoke` 开关），通过才发布；也可以手动跑 `smoke-qemu` workflow 指定任意 Release tag
