# Tesla USB 刷写工具（Mac / Windows）

给 [tesla-30012-oneclick-root](https://github.com/emo666/tesla-30012-oneclick-root)（300.12 · LVM 触发）和
[tesla-20011-oneclick-root](https://github.com/emo666/tesla-20011-oneclick-root)（200.11 · N-2 触发）
两个项目用的**图形化做盘工具**：不用命令行，选好选项点一下就能把 U 盘做好。

界面与《Tesla 车机 U 盘刷写工具》相同风格：

1. **选择车机平台**：Tesla INFOZ · AMD Ryzen（已验证）／ Tesla MCU2 · Intel Atom（实验性，未实车验证）
2. **选择固件版本**：2026.26.300.12（LVM 触发整盘镜像）／ 2026.26.200.11 及以下（N-2 触发，FAT32 安装盘，会格式化）
3. **选择动作**：安装 PlaidBox + EAP + 召唤 1000m（推荐）／ **仅验证 root**（只写标记与日志，不装任何东西）
4. **选择 U 盘**（只列出 USB 磁盘）→ 点 **开始写入 U 盘**

## 下载

| 文件 | 平台 | 用法 |
|---|---|---|
| `dist/Tesla USB 刷写工具_全平台(Mac+Win).zip` | Mac + Windows 合并包 | 解压一次即用：Mac 双击 `.app`；Windows 双击 `Tesla USB 刷写工具.bat`（单文件） |
| `dist/Tesla USB 刷写工具_Mac.zip` | macOS 12+（Apple Silicon / Intel） | 解压 → 双击 `Tesla USB 刷写工具.app` → 输入管理员密码 |
| `dist/Tesla USB 刷写工具_Windows.zip` | Windows 10 / 11 | 解压 → 双击 `Tesla USB 刷写工具.bat`（单文件，自动请求管理员权限） |

校验：`dist/SHA256SUMS.txt`

## 「仅验证 root」是什么

- **300.12**：写入 `usb-30012-verify.img.gz`（同一 LVM 触发镜像，但车机拿到 root 后只执行验证脚本）
- **200.11**：U 盘里的 `tesla-eap/run.sh` 换成只写标记的版本

root 成功后在车机上会留下：
- 标记文件：`/home/tesla/.root-verified`
- 日志：`/home/tesla/root-verify.log`（含 `id -u`、`uname -a`）

用于先确认这台车能不能 root，再决定是否做完整一键盘。

## 注意

- 写入会**清空整块 U 盘**；300.12 镜像写入后系统提示"需要格式化"属正常，**请勿格式化**。
- 200.11 方式要求 U 盘逻辑扇区为 512B（大多数 U 盘是；4096B 的不行）。
- U 盘插**手套箱 USB 数据口**，车机 P 档、屏幕亮着；只用于本人拥有或已授权的车辆。
- Mac 版写盘通过系统管理员授权（osascript），不需要手动 `sudo`；若提示无法写盘，检查
  系统设置 → 隐私与安全性 → 完全磁盘访问权限。
- 300.12 完整一键包含：root → EAP → 召唤 1000m → 安装 PlaidBox（首次安装 PlaidBox 需车机联网）。

## 源码

- `mac/UsbWriter.swift` + `mac/build_app.sh`：macOS 原生 AppKit（swiftc 编译，无第三方依赖）
- `windows/TeslaUsbWriter.ps1`：PowerShell WinForms（无第三方依赖）
- `resources/`：镜像与 payload（`usb-30012-full/verify.img.gz`、`payload20011-full/verify`、`n2_payload.bin`、`make_usb.py`）
