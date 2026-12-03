#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")"

# 用法：
#   bash make-dmg.sh [SnowTale.app 路径]
#   HEADLESS=1 bash make-dmg.sh [SnowTale.app 路径]   # CI / 无 Finder 会话环境，跳过布局脚本
APP_SRC="${1:-$HOME/Applications/SnowTale.app}"
if [ ! -d "$APP_SRC" ]; then
    echo "错误：未找到 $APP_SRC，请先运行 ./make-app.sh"
    exit 1
fi

HEADLESS="${HEADLESS:-0}"
VOL_NAME="SnowTale"
DMG_FINAL="$(pwd)/SnowTale.dmg"
RW_DMG="/tmp/SnowTale_rw.dmg"
STAGING="/tmp/SnowTale_dmg_staging"
BG_PNG="/tmp/snowtale_dmg_bg.png"

rm -rf "$STAGING" "$RW_DMG" "$DMG_FINAL" "$BG_PNG"
mkdir -p "$STAGING/.background"

# 1. 使用 Swift + CoreGraphics 绘制精致高分 DMG 安装引导背景图 (720x460 @2x)
swift - "$BG_PNG" <<'SWIFT'
import Cocoa

let outPath = CommandLine.arguments[1]
let W: CGFloat = 720
let H: CGFloat = 460
let scale: CGFloat = 2

func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: CGColorSpaceCreateDeviceRGB(), components: [r, g, b, a])!
}

let cs = CGColorSpaceCreateDeviceRGB()
guard let ctx = CGContext(data: nil, width: Int(W * scale), height: Int(H * scale),
                          bitsPerComponent: 8, bytesPerRow: 0, space: cs,
                          bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else {
    fatalError("CGContext failed")
}
ctx.scaleBy(x: scale, y: scale)

// 深蓝极光夜空渐变背景
if let grad = CGGradient(colorsSpace: cs,
                         colors: [rgba(0.06, 0.10, 0.22), rgba(0.10, 0.17, 0.34), rgba(0.07, 0.11, 0.23)] as CFArray,
                         locations: [0.0, 0.5, 1.0]) {
    ctx.drawLinearGradient(grad, start: CGPoint(x: 0, y: H), end: CGPoint(x: W, y: 0), options: [])
}

// 柔和极光与暖金氛围光晕
func glow(_ cx: CGFloat, _ cy: CGFloat, _ r: CGFloat, _ col: CGColor) {
    if let g = CGGradient(colorsSpace: cs, colors: [col, rgba(0, 0, 0, 0)] as CFArray, locations: [0, 1]) {
        ctx.drawRadialGradient(g, startCenter: CGPoint(x: cx, y: cy), startRadius: 0,
                               endCenter: CGPoint(x: cx, y: cy), endRadius: r, options: [])
    }
}
glow(185, 250, 220, rgba(0.24, 0.72, 0.96, 0.22))
glow(535, 250, 220, rgba(0.98, 0.76, 0.34, 0.18))

// 散落雪点装饰
var s: UInt64 = 12252026
func rnd(_ lo: CGFloat, _ hi: CGFloat) -> CGFloat {
    s = s &* 6364136223846793005 &+ 1442695040888963407
    return lo + (hi - lo) * (CGFloat((s >> 33) & 0x7fffffff) / CGFloat(0x7fffffff))
}
for _ in 0..<60 {
    let r = rnd(0.8, 2.4)
    ctx.setFillColor(rgba(1, 1, 1, rnd(0.18, 0.65)))
    ctx.fillEllipse(in: CGRect(x: rnd(10, W - 10), y: rnd(10, H - 10), width: r * 2, height: r * 2))
}

// 两个虚线圆角投放区提示框（对应 Finder 中 185,240 与 535,240 图标位置）
ctx.saveGState()
ctx.setStrokeColor(rgba(1, 1, 1, 0.22))
ctx.setLineWidth(1.5)
ctx.setLineDash(phase: 0, lengths: [6, 5])
for cx in [CGFloat(185), CGFloat(535)] {
    let box = CGRect(x: cx - 76, y: 158, width: 152, height: 152)
    ctx.addPath(CGPath(roundedRect: box, cornerWidth: 22, cornerHeight: 22, transform: nil))
    ctx.strokePath()
}
ctx.restoreGState()

// 中央暖金渐变指示箭头（从左向右）
ctx.saveGState()
ctx.setStrokeColor(rgba(0.98, 0.84, 0.42, 0.95))
ctx.setLineWidth(4.5)
ctx.setLineCap(.round)
ctx.setLineJoin(.round)
let ay: CGFloat = 236
ctx.move(to: CGPoint(x: 292, y: ay))
ctx.addLine(to: CGPoint(x: 422, y: ay))
ctx.move(to: CGPoint(x: 404, y: ay + 15))
ctx.addLine(to: CGPoint(x: 424, y: ay))
ctx.addLine(to: CGPoint(x: 404, y: ay - 15))
ctx.strokePath()
ctx.restoreGState()

// 下方居中的首次打开说明卡片（一眼可见，解决未公证应用首次拦截提示）
ctx.saveGState()
let cardRect = CGRect(x: 56, y: 74, width: W - 112, height: 64)
let cardPath = CGPath(roundedRect: cardRect, cornerWidth: 14, cornerHeight: 14, transform: nil)
ctx.addPath(cardPath)
ctx.setFillColor(rgba(0.04, 0.08, 0.18, 0.62))
ctx.fillPath()
ctx.addPath(cardPath)
ctx.setStrokeColor(rgba(0.98, 0.80, 0.38, 0.36))
ctx.setLineWidth(1.2)
ctx.strokePath()
ctx.restoreGState()

// 用 NSGraphicsContext 绘制高清中文/英文安装提示文案
let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(W * scale), pixelsHigh: Int(H * scale),
                           bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                           colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0)!
rep.size = NSSize(width: W, height: H)
NSGraphicsContext.saveGraphicsState()
let nsg = NSGraphicsContext(bitmapImageRep: rep)!
NSGraphicsContext.current = nsg
if let baseImg = ctx.makeImage() {
    nsg.cgContext.draw(baseImg, in: CGRect(x: 0, y: 0, width: W, height: H))
}

func drawText(_ str: String, y: CGFloat, size: CGFloat, weight: NSFont.Weight, color: NSColor) {
    let para = NSMutableParagraphStyle(); para.alignment = .center
    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: size, weight: weight),
        .foregroundColor: color,
        .paragraphStyle: para,
    ]
    NSAttributedString(string: str, attributes: attrs).draw(in: CGRect(x: 40, y: y, width: W - 80, height: size + 14))
}

drawText("SnowTale · 冬日圣诞桌面下雪", y: 382, size: 22, weight: .bold, color: .white)
drawText("将左侧 SnowTale 拖入右侧「应用程序」文件夹即可完成安装", y: 348, size: 13.5, weight: .medium,
         color: NSColor(calibratedRed: 0.98, green: 0.88, blue: 0.56, alpha: 0.96))
drawText("首次打开若提示“无法验证开发者 / 包含恶意软件”：", y: 112, size: 12, weight: .semibold,
         color: NSColor(calibratedRed: 0.98, green: 0.86, blue: 0.50, alpha: 0.98))
drawText("右键点 SnowTale → 打开；若仍拦截，前往 系统设置 → 隐私与安全性 → 仍要打开", y: 88, size: 11.5, weight: .regular,
         color: NSColor(calibratedWhite: 1, alpha: 0.88))
drawText("Drag SnowTale into Applications to install", y: 38, size: 11.5, weight: .regular,
         color: NSColor(calibratedWhite: 1, alpha: 0.56))
NSGraphicsContext.restoreGraphicsState()

try rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: outPath))
SWIFT

cp -R "$APP_SRC" "$STAGING/SnowTale.app"
ln -s /Applications "$STAGING/Applications"

# 无头环境（GitHub Actions 等）：Finder 不一定可用，AppleScript 布局会失败，直接生成压缩只读镜像
if [ "$HEADLESS" = "1" ]; then
    echo "❄︎ HEADLESS=1：跳过 Finder 布局脚本，直接生成压缩 DMG"
    hdiutil create -srcfolder "$STAGING" -volname "$VOL_NAME" -fs HFS+ \
        -format UDZO -imagekey zlib-level=9 -o "$DMG_FINAL" >/dev/null
    rm -rf "$STAGING" "$BG_PNG"
    echo "❄︎ 已生成 Mac 安装包：$DMG_FINAL ($(du -h "$DMG_FINAL" | awk '{print $1}'))"
    exit 0
fi

cp "$BG_PNG" "$STAGING/.background/bg.png"

# 2. 先卸载残留同名挂载卷，再创建可读写临时 DMG 并用 Finder 设置窗口布局与拖拽指引背景
for v in /Volumes/${VOL_NAME}*; do
    [ -e "$v" ] && hdiutil detach "$v" -force >/dev/null 2>&1 || true
done
hdiutil create -srcfolder "$STAGING" -volname "$VOL_NAME" -fs HFS+ -fsargs "-c c=64,a=16,e=16" -format UDRW -size 180m "$RW_DMG" >/dev/null

MOUNT_DIR=$(hdiutil attach -readwrite -noverify -noautoopen "$RW_DMG" | grep -E '/Volumes/' | awk '{for(i=3;i<=NF;i++) printf "%s%s", $i, (i==NF?"":" ")}')
VOL_MOUNT_NAME=$(basename "$MOUNT_DIR")
echo "❄︎ 已挂载临时镜像：$MOUNT_DIR ($VOL_MOUNT_NAME)"

osascript <<OSA
tell application "Finder"
    tell disk "$VOL_MOUNT_NAME"
        open
        set current view of container window to icon view
        set toolbar visible of container window to false
        set statusbar visible of container window to false
        set pathbar visible of container window to false
        set the bounds of container window to {320, 180, 1040, 640}
        set viewOptions to the icon view options of container window
        set arrangement of viewOptions to not arranged
        set icon size of viewOptions to 104
        set text size of viewOptions to 13
        set background picture of viewOptions to file ".background:bg.png"
        set position of item "SnowTale.app" of container window to {185, 224}
        set position of item "Applications" of container window to {535, 224}
        set the bounds of container window to {320, 180, 1040, 640}
        close
        open
        set the bounds of container window to {320, 180, 1040, 640}
        update without registering applications
        delay 1.2
        close
    end tell
end tell
OSA

sync
ls -la "$MOUNT_DIR/.DS_Store" >/dev/null
hdiutil detach "$MOUNT_DIR" >/dev/null

# 3. 转换为压缩只读正式分发 DMG
hdiutil convert "$RW_DMG" -format UDZO -imagekey zlib-level=9 -o "$DMG_FINAL" >/dev/null
rm -rf "$STAGING" "$RW_DMG" "$BG_PNG"

echo "❄︎ 已生成 Mac 安装包：$DMG_FINAL ($(du -h "$DMG_FINAL" | awk '{print $1}'))"
