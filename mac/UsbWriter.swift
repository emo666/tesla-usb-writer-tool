import Cocoa

// Tesla 车机 U 盘刷写工具 (Mac 版)
// 平台/版本/动作三选 → 列出 USB 盘 → 写入（管理员授权）→ 日志
// 写入模式：
//   300.12 (LVM 触发): 解压整盘镜像 → dd 写整盘
//   200.11 (N-2 触发): 调用内置 make_usb.py（MBR+FAT32 分区 + payload + N-2 扇区）

let kHasGUI = CommandLine.arguments.count == 1 || CommandLine.arguments.contains("--gui")

func resURL(_ name: String) -> URL? {
    Bundle.main.resourceURL?.appendingPathComponent(name)
}

func run(_ args: [String], timeout: TimeInterval = 60) -> (Int32, String) {
    let p = Process()
    p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    p.arguments = args
    let pipe = Pipe()
    p.standardOutput = pipe
    p.standardError = pipe
    do { try p.run() } catch { return (127, "启动失败: \(error)") }
    let deadline = Date().addingTimeInterval(timeout)
    while p.isRunning && Date() < deadline { usleep(50000) }
    if p.isRunning { p.terminate() }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    return (p.isRunning ? 124 : p.terminationStatus, String(data: data, encoding: .utf8) ?? "")
}

struct UsbDisk {
    let dev: String        // /dev/diskN
    let sizeBytes: Int
    let model: String
    let volume: String
    var label: String {
        let gb = Double(sizeBytes) / 1e9
        var s = String(format: "%@ · %.1f GB · %@", dev, gb, model)
        if !volume.isEmpty { s += " · 卷 \(volume)" }
        return s
    }
}

func listUsbDisks() -> [UsbDisk] {
    let (rc, out) = run(["/usr/sbin/diskutil", "list", "-plist", "external", "physical"])
    guard rc == 0 else { return [] }
    guard let data = out.data(using: .utf8),
          let plist = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil),
          let all = plist as? [String: Any],
          let disks = all["AllDisksAndPartitions"] as? [[String: Any]] else { return [] }
    var result: [UsbDisk] = []
    for d in disks {
        guard let id = d["DeviceIdentifier"] as? String else { continue }
        let dev = "/dev/" + id
        let (rc2, out2) = run(["/usr/sbin/diskutil", "info", "-plist", dev])
        guard rc2 == 0,
              let d2 = out2.data(using: .utf8),
              let p2 = try? PropertyListSerialization.propertyList(from: d2, options: [], format: nil),
              let info = p2 as? [String: Any] else { continue }
        if info["Internal"] as? Bool == true { continue }
        if info["WholeDisk"] as? Bool != true { continue }
        let bus = (info["BusProtocol"] as? String ?? "").uppercased()
        let rem = info["RemovableMedia"] as? Bool == true || info["RemovableMediaOrUSB"] as? Bool == true
        guard bus.hasPrefix("USB") || rem else { continue }
        let size = info["TotalSize"] as? Int ?? (info["TotalSize"] as? NSNumber)?.intValue ?? 0
        if size < 300_000_000 { continue }             // 至少 ~300MB
        if size > 600_000_000_000 { continue }         // >600GB 视为硬盘，排除
        let model = info["Device / Media Name"] as? String ?? info["MediaName"] as? String ?? "?"
        let volume = (d["VolumeName"] as? String) ?? ((d["Partitions"] as? [[String: Any]])?.first?["VolumeName"] as? String) ?? ""
        result.append(UsbDisk(dev: dev, sizeBytes: size, model: model.trimmingCharacters(in: .whitespaces), volume: volume))
    }
    return result
}

func shellQuote(_ s: String) -> String { "'" + s.replacingOccurrences(of: "'", with: "'\\''") + "'" }

func makeAdminScript(_ lines: [String]) -> String? {
    let dir = FileManager.default.temporaryDirectory
    let path = dir.appendingPathComponent("tesla-usb-\(Int(Date().timeIntervalSince1970)).sh")
    let body = "#!/bin/bash\nset -e\nexport PATH=/usr/sbin:/usr/bin:/sbin:/bin:$PATH\n" + lines.joined(separator: "\n") + "\n"
    do {
        try body.data(using: .utf8)!.write(to: path)
        let _ = run(["/bin/chmod", "755", path.path])
        return path.path
    } catch { return nil }
}

func runAdmin(_ scriptPath: String, log: @escaping (String) -> Void, done: @escaping (Bool, String) -> Void) {
    DispatchQueue.global(qos: .userInitiated).async {
        log("→ 等待管理员授权（输入开机密码）…")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        p.arguments = ["-e", "do shell script \(shellQuote("bash \(shellQuote(scriptPath))")) with administrator privileges"]
        let pipe = Pipe()
        p.standardOutput = pipe
        p.standardError = pipe
        var outData = Data()
        pipe.fileHandleForReading.readabilityHandler = { h in
            let chunk = h.availableData
            if chunk.count > 0 {
                outData.append(chunk)
                if let s = String(data: chunk, encoding: .utf8) { log(s) }
            }
        }
        do { try p.run() } catch { done(false, "授权执行失败: \(error)"); return }
        p.waitUntilExit()
        pipe.fileHandleForReading.readabilityHandler = nil
        let rest = pipe.fileHandleForReading.readDataToEndOfFile()
        outData.append(rest)
        let text = String(data: outData, encoding: .utf8) ?? ""
        done(p.terminationStatus == 0, text)
    }
}

// ---------- UI ----------
final class AppDelegate: NSObject, NSApplicationDelegate, NSTextViewDelegate {
    var window: NSWindow!
    var radioAMD: NSButton!, radioMCU: NSButton!
    var radio300: NSButton!, radio200: NSButton!
    var radioFull: NSButton!, radioVerify: NSButton!
    var diskPopup: NSPopUpButton!
    var disks: [UsbDisk] = []
    var logView: NSTextView!
    var writeBtn: NSButton!
    var writing = false
    var demoMode = false
    var shotPath: String?

    func takeScreenshot() {
        guard let path = shotPath, let cv = window.contentView else { exit(0) }
        window.contentView?.layoutSubtreeIfNeeded()
        cv.wantsLayer = true
        cv.layer?.backgroundColor = NSColor.white.cgColor
        let bounds = cv.bounds
        let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(bounds.width * 2), pixelsHigh: Int(bounds.height * 2),
                                   bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                   colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
        rep.size = bounds.size
        cv.cacheDisplay(in: bounds, to: rep)
        if let png = rep.representation(using: .png, properties: [:]) {
            do { try png.write(to: URL(fileURLWithPath: path)); print("shot saved \(path)") }
            catch { print("shot write failed: \(error)") }
        } else { print("shot failed") }
        exit(0)
    }

    func log(_ s: String) {
        DispatchQueue.main.async {
            let df = DateFormatter(); df.dateFormat = "[HH:mm:ss] "
            self.logView.textStorage?.append(NSAttributedString(string: df.string(from: Date()) + s + "\n"))
            self.logView.scrollRangeToVisible(NSRange(location: (self.logView.string as NSString).length, length: 0))
        }
    }

    func applicationDidFinishLaunching(_ n: Notification) {
        let win = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 760),
                           styleMask: [.titled, .closable], backing: .buffered, defer: false)
        win.title = "Tesla 车机 U 盘刷写工具"
        win.center()
        let v = NSView(frame: NSRect(x: 0, y: 0, width: 640, height: 760))
        var y: CGFloat = 728

        func add(_ t: NSTextField, h: CGFloat) { t.frame = NSRect(x: 24, y: y - h, width: 592, height: h); v.addSubview(t); y -= h + 4 }

        let title = NSTextField(labelWithString: "Tesla 车机 U 盘刷写工具")
        title.font = .boldSystemFont(ofSize: 20); add(title, h: 26)
        let sub = NSTextField(wrappingLabelWithString: "平台/版本怎么看：车机屏幕 → 设置 → 软件 → 额外车辆信息（处理器 / 固件版本）")
        sub.font = .systemFont(ofSize: 12); sub.textColor = .secondaryLabelColor; add(sub, h: 30)

        // AppKit 的 radio 按钮按“同一父视图”自动成组：每组必须放进独立容器，否则三组会互相排斥（只能选一个）
        func radioGroup(_ rows: Int) -> NSView {
            let rh: CGFloat = 21
            let h = CGFloat(rows) * rh + 2
            let gv = NSView(frame: NSRect(x: 0, y: y - h, width: 640, height: h))
            gv.autoresizingMask = []
            v.addSubview(gv); y -= h + 2
            return gv
        }
        func radio(_ title: String, sel: Selector?, tag: Int, in group: NSView, row: Int, rows: Int) -> NSButton {
            let b = NSButton(title: title, target: self, action: sel)
            b.setButtonType(.radio); b.tag = tag
            b.font = .systemFont(ofSize: 13)
            b.frame = NSRect(x: 40, y: CGFloat(rows - 1 - row) * 21, width: 560, height: 18)
            group.addSubview(b)
            return b
        }
        func section(_ s: String) {
            let l = NSTextField(labelWithString: s); l.font = .boldSystemFont(ofSize: 13)
            add(l, h: 18)
        }

        section("1. 选择车机平台")
        let gp = radioGroup(2)
        radioAMD = radio("Tesla INFOZ · AMD Ryzen — 已验证", sel: #selector(platformChanged), tag: 0, in: gp, row: 0, rows: 2); radioAMD.state = .on
        radioMCU = radio("Tesla MCU2 · Intel Atom — 实验性，未实车验证", sel: #selector(platformChanged), tag: 1, in: gp, row: 1, rows: 2)

        section("2. 选择固件版本")
        let gf = radioGroup(2)
        radio300 = radio("2026.26.300.12 —— LVM 触发 · 已验证", sel: #selector(platformChanged), tag: 0, in: gf, row: 0, rows: 2); radio300.state = .on
        radio200 = radio("2026.26.200.11 以下 —— N-2 触发（U 盘做成 FAT32 安装盘，会格式化）", sel: #selector(platformChanged), tag: 1, in: gf, row: 1, rows: 2)

        section("3. 选择动作")
        let ga = radioGroup(2)
        radioFull = radio("安装 PlaidBox + EAP + 召唤 1000m（推荐）", sel: #selector(platformChanged), tag: 0, in: ga, row: 0, rows: 2); radioFull.state = .on
        radioVerify = radio("仅验证 root（不安装任何东西）", sel: #selector(platformChanged), tag: 1, in: ga, row: 1, rows: 2)

        section("4. 选择 U 盘（只列出 USB 磁盘）")
        diskPopup = NSPopUpButton(frame: NSRect(x: 40, y: y - 26, width: 460, height: 26)); v.addSubview(diskPopup); y -= 30
        let refresh = NSButton(title: "刷新", target: self, action: #selector(refreshDisks))
        refresh.bezelStyle = .rounded; refresh.frame = NSRect(x: 510, y: y + 2, width: 80, height: 26); v.addSubview(refresh); y -= 10

        let warn = NSTextField(wrappingLabelWithString: "⚠ 写入会清空整块 U 盘；写入后系统提示「需要格式化」属正常现象，请勿格式化。")
        warn.font = .systemFont(ofSize: 12); warn.textColor = .systemOrange; add(warn, h: 30)

        writeBtn = NSButton(title: "开始写入 U 盘", target: self, action: #selector(startWrite))
        writeBtn.bezelStyle = .rounded; writeBtn.font = .boldSystemFont(ofSize: 15)
        writeBtn.layer?.backgroundColor = NSColor.systemRed.cgColor
        writeBtn.frame = NSRect(x: 24, y: y - 40, width: 592, height: 38); v.addSubview(writeBtn); y -= 46

        let tutBtn = NSButton(title: "📖 上车操作教程（按当前所选版本 / 动作显示）", target: self, action: #selector(showTutorial))
        tutBtn.bezelStyle = .rounded; tutBtn.font = .systemFont(ofSize: 12)
        tutBtn.frame = NSRect(x: 24, y: y - 24, width: 592, height: 24); v.addSubview(tutBtn); y -= 32

        let st = NSTextField(labelWithString: "就绪"); st.font = .systemFont(ofSize: 12); st.textColor = .secondaryLabelColor
        add(st, h: 16)

        let sv = NSScrollView(frame: NSRect(x: 24, y: 16, width: 592, height: y - 20))
        sv.hasVerticalScroller = true; sv.borderType = .bezelBorder
        logView = NSTextView(frame: sv.bounds)
        logView.isEditable = false; logView.font = NSFont.monospacedSystemFont(ofSize: 11, weight: .regular)
        logView.autoresizingMask = [.width]
        sv.documentView = logView
        v.addSubview(sv)

        win.contentView = v
        window = win
        NSApp.activate(ignoringOtherApps: true)
        win.makeKeyAndOrderFront(nil)
        if demoMode {
            disks = [
                UsbDisk(dev: "/dev/disk4", sizeBytes: 31_500_000_000, model: "SanDisk Ultra USB 3.0", volume: "SANDISK"),
                UsbDisk(dev: "/dev/disk5", sizeBytes: 15_400_000_000, model: "Kingston DataTraveler", volume: "KINGSTON"),
            ]
            diskPopup.removeAllItems()
            diskPopup.isEnabled = true
            for d in disks { diskPopup.addItem(withTitle: d.label) }
            diskPopup.selectItem(at: 0)
            log("发现 2 支 USB 磁盘（演示数据）")
        } else {
            refreshDisks()
        }
        log("就绪。请选择平台 / 固件版本 / 动作，插入 U 盘后点「刷新」。")
    }

    @objc func platformChanged() {}
    @objc func refreshDisks() {
        diskPopup.removeAllItems()
        DispatchQueue.global(qos: .userInitiated).async {
            let ds = listUsbDisks()
            DispatchQueue.main.async {
                self.disks = ds
                if ds.isEmpty {
                    self.diskPopup.addItem(withTitle: "未发现 USB 磁盘，请插入 U 盘后点「刷新」")
                    self.diskPopup.isEnabled = false
                } else {
                    self.diskPopup.isEnabled = true
                    for d in ds { self.diskPopup.addItem(withTitle: d.label) }
                }
            }
        }
    }

    func tutorialText(is200: Bool, verify: Bool) -> String {
        if is200 {
            var s = "上车操作（2026.26.200.11 及以下 · N-2 触发）：\n"
            s += "1) 车辆 P 档，车机屏幕亮着\n"
            s += "2) U 盘插手套箱里的 USB 数据口，等 5 秒\n"
            s += "3) 拔出 U 盘（拔出瞬间车机开始执行启动命令）\n"
            s += "4) 马上插回 U 盘并保持插着（插回后别再拔）\n"
            s += "5) 等 3~6 分钟，黑屏/重启属正常\n"
            if verify {
                s += "6) 验证：车机日志 /home/tesla/root-verify.log 出现 MARKER_OK 即 root 成功\n"
                s += "（确认成功后，再做完整一键盘即可安装 EAP / 召唤 / PlaidBox）"
            } else {
                s += "6) 完成：EAP 出现、PlaidBox 出现（首次安装需车机有网；没网会跳过，有网后再插拔一次重试）\n"
                s += "以后车机重启后恢复：插 5 秒 → 拔出 → 不用插回，等约 1 分钟自动重做"
            }
            return s
        }
        var s = "上车操作（2026.26.300.12 · LVM 触发镜像）：\n"
        s += "1) 车辆 P 档，车机屏幕亮起\n"
        s += "2) U 盘插手套箱里的 USB 数据口（不要用只供电的口 / 转接头）\n"
        s += "3) 等 1~2 分钟：屏幕会闪一下 / 短暂黑屏（UI 重启，属正常）\n"
        if verify {
            s += "4) 验证：车机日志 /home/tesla/root-verify.log 出现 MARKER_OK 即 root 成功\n"
            s += "（确认成功后，再做完整一键盘即可）"
        } else {
            s += "4) 完成：EAP 出现；PlaidBox 出现（首次安装需车机有网，没网会跳过，有网后再插一次即可）\n"
            s += "补丁在内存里：车机重启 / 休眠后失效，把 U 盘再插一次即可恢复；不拔就一直有效"
        }
        return s
    }

    func radioSelftest() -> String {
        radio200.performClick(nil)
        let a = radioAMD.state == .on && radioFull.state == .on && radio200.state == .on && radio300.state == .off
        radioVerify.performClick(nil)
        let b = radioAMD.state == .on && radioVerify.state == .on && radioFull.state == .off && radio200.state == .on
        radio300.performClick(nil)
        let c = radio300.state == .on && radio200.state == .off && radioVerify.state == .on && radioAMD.state == .on
        return "group1_kept=\(a) group2_kept=\(b) group3_kept=\(c) (all true = 三组互不影响)"
    }

    @objc func showTutorial() {
        let is200 = radio200.state == .on
        let verify = radioVerify.state == .on
        let a = NSAlert()
        a.messageText = "上车操作教程"
        a.informativeText = tutorialText(is200: is200, verify: verify)
        a.addButton(withTitle: "知道了")
        a.runModal()
    }

    @objc func startWrite() {
        guard !writing else { return }
        guard disks.count > 0, diskPopup.indexOfSelectedItem >= 0, diskPopup.indexOfSelectedItem < disks.count else {
            log("✗ 请先选择一支 U 盘"); return
        }
        let disk = disks[diskPopup.indexOfSelectedItem]
        let isMCU = radioMCU.state == .on
        let is200 = radio200.state == .on
        let verify = radioVerify.state == .on
        var extra = ""
        if isMCU { extra = "所选平台为 MCU2（Intel Atom）：该方案未实车验证，本工具仍按所选固件版本写入。\n" }
        let fw = is200 ? "2026.26.200.11（N-2 触发，U 盘会做成 FAT32 安装盘）" : "2026.26.300.12（LVM 触发镜像）"
        let act = verify ? "仅验证 root" : "安装 PlaidBox + EAP + 召唤 1000m"
        let alert = NSAlert()
        alert.messageText = "确认写入 \(disk.dev)？"
        alert.informativeText = "\(extra)固件版本：\(fw)\n动作：\(act)\n\n将清空 \(disk.dev) 整块 U 盘的数据，不可恢复。"
        alert.addButton(withTitle: "写入")
        alert.addButton(withTitle: "取消")
        alert.alertStyle = .warning
        let r = alert.runModal()
        guard r == .alertFirstButtonReturn else { log("已取消"); return }

        writing = true
        writeBtn.isEnabled = false
        DispatchQueue.global(qos: .userInitiated).async { [weak self] in
            guard let self = self else { return }
            if is200 { self.write200(disk: disk, verify: verify) }
            else { self.write300(disk: disk, verify: verify) }
        }
    }

    func finish(_ ok: Bool, tail: String) {
        DispatchQueue.main.async {
            self.writing = false
            self.writeBtn.isEnabled = true
            self.log(ok ? "✓ 完成" : "✗ 失败")
            if !tail.isEmpty { self.log(tail) }
            if ok {
                let a = NSAlert()
                a.messageText = "制作完成"
                a.informativeText = tail.isEmpty ? "可以拔下 U 盘了。" : tail
                a.runModal()
            }
        }
    }

    // 300.12：解压镜像 → dd 整盘 → 弹出
    func write300(disk: UsbDisk, verify: Bool) {
        let resName = verify ? "usb-30012-verify.img.gz" : "usb-30012-full.img.gz"
        guard let res = resURL(resName) else {
            self.finish(false, tail: "缺少资源文件 \(resName)（App 包不完整）"); return
        }
        self.log("→ 解压镜像 \(resName) …")
        let img = FileManager.default.temporaryDirectory.appendingPathComponent("tesla-usb-30012.img")
        let (rc2, out2) = run(["/bin/sh", "-c", "gzip -dc \(shellQuote(res.path)) > \(shellQuote(img.path))"], timeout: 300)
        if rc2 != 0 { self.finish(false, tail: "解压失败: \(out2)"); return }
        let attrs = try? FileManager.default.attributesOfItem(atPath: img.path)
        let sz = (attrs?[.size] as? NSNumber)?.intValue ?? 0
        guard sz == 134_217_728 else {
            self.finish(false, tail: "解压后镜像大小异常（\(sz) B，应为 134217728 B）"); return
        }
        self.log("→ 镜像就绪（128 MiB）。开始写入 \(disk.dev) …（约 30–90 秒，请勿拔盘）")
        guard let script = makeAdminScript([
            "dd if=\(shellQuote(img.path)) of=\(shellQuote(disk.dev.replacingOccurrences(of: "/dev/disk", with: "/dev/rdisk"))) bs=1m conv=sync",
            "sync",
            "diskutil eject \(disk.dev) || true"
        ]) else { self.finish(false, tail: "生成写入脚本失败"); return }
        runAdmin(script, log: self.log) { ok, _ in
            do { try FileManager.default.removeItem(at: img) } catch {}
            if ok {
                self.finish(true, tail: "✓ U 盘已写入并弹出。\n\n" + self.tutorialText(is200: false, verify: verify))
            } else {
                self.finish(false, tail: "写入失败（若提示无法写入：到 系统设置→隐私与安全性→完全磁盘访问权限 给本 App / 终端授权后重试）")
            }
        }
    }

    // 200.11：调用内置 make_usb.py
    func write200(disk: UsbDisk, verify: Bool) {
        guard let res = resURL("") else { self.finish(false, tail: "资源目录缺失"); return }
        let payload = verify ? res.appendingPathComponent("payload20011-verify/tesla-eap") : res.appendingPathComponent("payload20011-full/tesla-eap")
        guard let mk = resURL("make_usb.py") else { self.finish(false, tail: "缺少 make_usb.py"); return }
        // 检查 python3
        let (prc, _) = run(["/usr/bin/python3", "-c", "import plistlib"])
        guard prc == 0 else {
            self.finish(false, tail: "系统缺少 python3（安装 Xcode Command Line Tools：xcode-select --install）"); return
        }
        self.log("→ 开始制作 200.11 配置盘（分区 + payload + N-2 扇区）…")
        let bk = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents/tesla-usb-backups")
        try? FileManager.default.createDirectory(at: bk, withIntermediateDirectories: true)
        guard let script = makeAdminScript([
            "export TESLA_USB_BACKUP_DIR=\(shellQuote(bk.path))",
            "/usr/bin/python3 \(shellQuote(mk.path)) \(disk.dev) --yes --payload-dir \(shellQuote(payload.path))"
        ]) else { self.finish(false, tail: "生成脚本失败"); return }
        runAdmin(script, log: self.log) { ok, _ in
            if ok {
                self.finish(true, tail: "✓ 制作完成，弹出 U 盘后上车。\n\n" + self.tutorialText(is200: true, verify: verify))
            } else {
                self.finish(false, tail: "制作失败（常见：未给终端/App 完全磁盘访问权限；或盘 4096 扇区不支持）")
            }
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.regular)
app.appearance = NSAppearance(named: .aqua)
let delegate = AppDelegate()
app.delegate = delegate

let cliArg = CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : ""
if !kHasGUI {
    if cliArg == "--list" {
        let ds = listUsbDisks()
        if ds.isEmpty { print("未发现 USB 磁盘") } else { ds.forEach { print($0.label) } }
        exit(0)
    }
}
let shotPath: String? = {
    if let i = CommandLine.arguments.firstIndex(of: "--screenshot"), i + 1 < CommandLine.arguments.count {
        return CommandLine.arguments[i + 1]
    }
    return nil
}()
if let sp = shotPath {
    delegate.demoMode = true
    delegate.shotPath = sp
    DispatchQueue.main.asyncAfter(deadline: .now() + 3.0) { delegate.takeScreenshot() }
} else if cliArg == "--selftest" {
    DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
        print("GUI selftest: " + delegate.radioSelftest())
        exit(0)
    }
}
app.run()
