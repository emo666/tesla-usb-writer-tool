#!/bin/bash
# 编译并打包 Mac 版「Tesla USB 刷写工具.app」
set -e
cd "$(dirname "$0")"
RES="../resources"
DIST="../dist"
mkdir -p "$DIST"

echo "→ swiftc 编译…"
swiftc -O UsbWriter.swift -o /tmp/UsbWriterBin

APP="Tesla USB 刷写工具.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp /tmp/UsbWriterBin "$APP/Contents/MacOS/TeslaUsbWriter"
chmod 755 "$APP/Contents/MacOS/TeslaUsbWriter"

cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Tesla USB 刷写工具</string>
  <key>CFBundleDisplayName</key><string>Tesla USB 刷写工具</string>
  <key>CFBundleExecutable</key><string>TeslaUsbWriter</string>
  <key>CFBundleIdentifier</key><string>com.emo666.tesla-usb-writer</string>
  <key>CFBundleVersion</key><string>1.0.0</string>
  <key>CFBundleShortVersionString</key><string>1.0.0</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>LSMinimumSystemVersion</key><string>12.0</string>
</dict>
</plist>
EOF

cp "$RES/usb-30012-full.img.gz" "$RES/usb-30012-verify.img.gz" "$RES/make_usb.py" "$APP/Contents/Resources/"
cp -R "$RES/payload20011-full" "$RES/payload20011-verify" "$APP/Contents/Resources/"

codesign --force -s - "$APP" >/dev/null 2>&1 || true
echo "→ 打包 zip…"
rm -f "$DIST/Tesla USB 刷写工具_Mac.zip"
ditto -c -k --keepParent "$APP" "$DIST/Tesla USB 刷写工具_Mac.zip"
echo "完成: $DIST/Tesla USB 刷写工具_Mac.zip"
