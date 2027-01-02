#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""制作 2026.26.200.11 车机离线配置工具盘（macOS，个人自用车辆）。

用法（需要管理员权限写整盘）：
    sudo python3 make_usb.py --list             # 列出当前外置 U 盘
    sudo python3 make_usb.py                    # 交互选择并制作（输入 YES 确认）
    sudo python3 make_usb.py /dev/diskN         # 指定盘制作

写入内容：MBR + FAT32（卷标 TESLA，留出尾部未分配区）→ 拷 payload/tesla-eap/ 配置文件
          → 在整盘 N-2 扇区写 512B 标签扇区（本机识别的磁盘标签格式，含目录名）。
"""
import hashlib
import os
import plistlib
import shutil
import subprocess
import sys
import time
from pathlib import Path

HERE = Path(__file__).resolve().parent
PAYLOAD_SRC = HERE / "payload" / "tesla-eap"
N2_PAYLOAD = HERE / "n2_payload.bin"
import sys as _sys
import tempfile
def _parse_opts(argv):
    """提取 --payload-dir/--n2 可选参数，返回剩余参数"""
    rest, pd, n2p = [], None, None
    i = 0
    while i < len(argv):
        a = argv[i]
        if a == "--payload-dir" and i + 1 < len(argv):
            pd = Path(argv[i + 1]); i += 2; continue
        if a == "--n2" and i + 1 < len(argv):
            n2p = Path(argv[i + 1]); i += 2; continue
        rest.append(a); i += 1
    return rest, pd, n2p

DEST_NAME = "tesla-eap"
SECTOR = 512


def sh(args, timeout=300):
    return subprocess.run(args, capture_output=True, text=True, timeout=timeout)


def shb(args, timeout=60):
    return subprocess.run(args, capture_output=True, timeout=timeout)


def die(msg, code=1):
    print("✗ " + msg)
    sys.exit(code)


def list_external():
    p = sh(["diskutil", "list", "-plist", "external", "physical"])
    if p.returncode != 0:
        return []
    try:
        data = plistlib.loads(p.stdout.encode())
    except Exception:
        return []
    out = []
    for d in data.get("AllDisksAndPartitions", []):
        dev = d.get("DeviceIdentifier")
        if not dev:
            continue
        out.append({
            "dev": "/dev/" + dev,
            "size": int(d.get("Size") or 0),
            "content": d.get("Content") or "",
        })
    return out


def info(dev):
    p = sh(["diskutil", "info", "-plist", dev])
    if p.returncode != 0:
        return None
    try:
        return plistlib.loads(p.stdout.encode())
    except Exception:
        return None


def sha256_file(path):
    h = hashlib.sha256()
    with open(path, "rb") as f:
        for b in iter(lambda: f.read(1 << 20), b""):
            h.update(b)
    return h.hexdigest()


def main():
    args, _pd, _n2p = _parse_opts([a for a in sys.argv[1:] if a not in ("--yes", "-y")])
    if _pd: globals()["PAYLOAD_SRC"] = Path(_pd)
    if _n2p: globals()["N2_PAYLOAD"] = Path(_n2p)
    assume_yes = len(args) != len(sys.argv[1:])

    list_only = bool(args) and args[0] in ("--list", "-l")
    if not args or list_only:
        lst = list_external()
        if not lst:
            print("没找到外置 U 盘。请插上 U 盘后重试。")
            return 0
        print("检测到外置 U 盘：")
        for idx, d in enumerate(lst, 1):
            i = info(d["dev"]) or {}
            print("  [%d] %-12s %6.1f GB  %s  %s" % (
                idx, d["dev"], d["size"] / 1e9,
                i.get("MediaName") or i.get("Device / Media Name") or "?",
                "已挂载" if i.get("MountPoint") else "未挂载"))
        if list_only:
            print("\n用法：sudo python3 make_usb.py /dev/diskN")
            return 0
        if len(lst) == 1:
            dev = lst[0]["dev"]
            print("使用唯一的 U 盘：%s" % dev)
        else:
            sel = input("输入序号选择要制作的 U 盘（1-%d）：" % len(lst)).strip()
            try:
                dev = lst[int(sel) - 1]["dev"]
            except Exception:
                die("无效选择")
    else:
        dev = args[0]
    if not dev.startswith("/dev/disk"):
        die("参数应为整盘设备，例如 /dev/disk4（用 --list 查看）")
    if os.geteuid() != 0:
        die("需要管理员权限：请用  sudo python3 make_usb.py %s" % dev)

    i = info(dev)
    if not i:
        die("读不到 %s 的信息" % dev)
    if i.get("Internal") or not i.get("WholeDisk"):
        die("%s 不是外置整盘 U 盘（内置盘 / 分区一律拒绝）" % dev)
    bus = str(i.get("BusProtocol") or "")
    removable = bool(i.get("RemovableMedia") or i.get("RemovableMediaOrExternalDevice"))
    if not (bus.upper().startswith("USB") or removable):
        die("无法确认 %s 是 USB 外置磁盘（BusProtocol=%s）" % (dev, bus))
    total = int(i.get("TotalSize") or 0)
    bs = int(i.get("DeviceBlockSize") or 0)
    if bs != SECTOR:
        die("该盘逻辑块大小 %d B，需要 512 B；换一支 U 盘" % bs)
    if total < 320 * 1024 * 1024:
        die("U 盘太小（至少 320MB）")
    if total > 600 * 1024 ** 3:
        die("磁盘超过 600GB，疑似硬盘，拒绝")

    # 分区大小：整盘尽量都用上（FAT32 上限 32000MB），尾部留 64MB 给 N-2 扇区（与社区已验证的布局一致）
    total_mb = total // (1024 * 1024)
    part_mb = min(total_mb - 64, 32000)
    if part_mb < 256:
        die("U 盘容量过小（至少需要约 320MB）")
    if total_mb - part_mb < 64:
        die("U 盘容量不足，无法在尾部留出未分配区")

    print("即将制作 2026.26.200.11 车机配置工具盘：")
    print("  设备      : %s" % dev)
    print("  型号/容量 : %s / %.1f GB" % (i.get("MediaName") or "?", total / 1e9))
    print("  分区      : MBR + FAT32 卷标 TESLA，%d MB（尾部保留约 %d MB 未分配给 N-2）" % (part_mb, total_mb - part_mb))
    print("  N-2 扇区  : LBA %d（整盘倒数第二个扇区）" % (total // SECTOR - 2))
    print("⚠️ 会清空 %s 整盘数据，不可恢复。" % dev)
    if not assume_yes:
        if input("确认请输入 YES：").strip() != "YES":
            print("已取消")
            return 1

    for f in (PAYLOAD_SRC / "run.sh", N2_PAYLOAD):
        if not f.is_file():
            die("缺少文件：%s" % f)

    print("→ 卸载并格式化（MBR + FAT32，尾部留空）…")
    sh(["diskutil", "unmountDisk", "force", dev])
    p = sh(["diskutil", "partitionDisk", dev, "2", "MBR", "MS-DOS FAT32", "TESLA",
            "%dM" % part_mb, "Free Space", "FREE", "0"], timeout=300)
    if p.returncode != 0:
        die("格式化失败：%s" % (p.stderr or p.stdout).strip()[:400])

    print("→ 等待 U 盘挂载…")
    mount_point = ""
    for _ in range(40):
        time.sleep(0.5)
        pi = info(dev + "s1") or {}
        mp = str(pi.get("MountPoint") or "")
        if mp:
            mount_point = mp
            break
    if not mount_point:
        die("格式化后没等到挂载卷（/Volumes/TESLA）")
    print("  已挂载：%s" % mount_point)

    print("→ 复制一键脚本到 U 盘并校验…")
    dst = Path(mount_point) / DEST_NAME
    if dst.exists():
        shutil.rmtree(dst)
    dst.mkdir(parents=True)
    for src in sorted(PAYLOAD_SRC.rglob("*")):
        if src.is_dir():
            (dst / src.relative_to(PAYLOAD_SRC)).mkdir(parents=True, exist_ok=True)
            continue
        rel = src.relative_to(PAYLOAD_SRC)
        target = dst / rel
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copy2(src, target)
        if sha256_file(src) != sha256_file(target):
            die("复制校验失败：%s" % rel)
        print("  %s (%d B)" % (rel, src.stat().st_size))

    print("→ 写入 N-2 触发扇区并回读校验…")
    sh(["diskutil", "unmountDisk", "force", dev])
    raw = dev.replace("/dev/disk", "/dev/rdisk")
    total_sectors = total // SECTOR
    n2 = total_sectors - 2
    payload = N2_PAYLOAD.read_bytes()
    if len(payload) != SECTOR:
        die("n2_payload.bin 必须是 512 字节")

    bdir_src = os.environ.get("TESLA_USB_BACKUP_DIR")
    bdir = Path(bdir_src) if bdir_src else (HERE / "backups")
    try:
        bdir.mkdir(exist_ok=True, parents=True)
    except Exception:
        bdir = Path(tempfile.mkdtemp(prefix="tesla-n2-backup-"))
    backup = bdir / ("n2-orig-%s-%d.bin" % (dev.replace("/dev/", ""), int(time.time())))
    r = sh(["dd", "if=" + raw, "of=" + str(backup), "bs=512", "skip=%d" % n2, "count=1"], timeout=60)
    if r.returncode != 0 or not backup.is_file() or backup.stat().st_size != SECTOR:
        die("读取原 N-2 扇区失败：%s\n  （如提示 Operation not permitted：到 系统设置→隐私与安全性→完全磁盘访问权限，"
            "给「终端」打开后再试）" % (r.stderr or "").strip()[:200])

    r = sh(["dd", "if=" + str(N2_PAYLOAD), "of=" + raw, "bs=512", "seek=%d" % n2,
            "count=1", "conv=notrunc"], timeout=60)
    if r.returncode != 0:
        die("写入 N-2 失败：%s" % (r.stderr or "").strip()[:200])
    sh(["sync"])

    rd = shb(["dd", "if=" + raw, "bs=512", "skip=%d" % n2, "count=1"], timeout=60)
    if rd.returncode != 0 or rd.stdout != payload:
        die("N-2 回读校验失败（内容与负载不一致），请不要使用这支盘")
    print("  N-2 扇区已写入并回读一致（sha256 %s…）" % hashlib.sha256(payload).hexdigest()[:16])

    sh(["diskutil", "mountDisk", dev], timeout=60)
    print("\n✓ 制作完成：%s" % dev)
    print("  1) 点「推出」或 diskutil eject %s 后拔下 U 盘" % dev)
    print("  2) 车机 P 档、亮屏：插上 U 盘等 5 秒 → 拔出 → 马上插回保持")
    print("  3) 等 3~6 分钟（屏幕闪/黑屏属正常），日志在车机 /home/tesla/eap/boot.log")
    return 0


if __name__ == "__main__":
    sys.exit(main())
