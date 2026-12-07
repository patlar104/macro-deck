#!/usr/bin/env bash
set -euo pipefail

# Packages MacroDeckApp into a standalone macOS .app bundle for either
# Production ("Macro Deck.app", port 9443) or Debug ("Macro Deck Debug.app", port 9444),
# and optionally installs it into ~/Applications.

usage() {
  cat <<'EOF'
Usage: scripts/package-macos-app.sh <prod|debug> [--install] [--open]

Options:
  --install   Install the .app bundle into ${INSTALL_DIR:-$HOME/Applications}
  --open      Launch the packaged/installed .app after building
EOF
}

[[ $# -ge 1 ]] || { usage; exit 1; }
VARIANT="$1"
shift

DO_INSTALL=0
DO_OPEN=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --install) DO_INSTALL=1 ;;
    --open) DO_OPEN=1 ;;
    -h|--help) usage; exit 0 ;;
    *) echo "Unknown option: $1" >&2; usage; exit 1 ;;
  esac
  shift
done

case "$VARIANT" in
  prod|production|release)
    ENV_VALUE="prod"
    SWIFT_CONFIG="release"
    APP_NAME="Macro Deck"
    BUNDLE_ID="com.macrodeck.macos"
    PORT="9443"
    ;;
  debug|dev)
    ENV_VALUE="debug"
    SWIFT_CONFIG="debug"
    APP_NAME="Macro Deck Debug"
    BUNDLE_ID="com.macrodeck.macos.debug"
    PORT="9444"
    ;;
  *)
    echo "Invalid variant: $VARIANT (expected 'prod' or 'debug')" >&2
    exit 1
    ;;
esac

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
SWIFT_HELPER="${ROOT_DIR}/scripts/macos-swift.sh"
MODULE_CACHE="${ROOT_DIR}/apps/macos/.build/module-cache"
DIST_DIR="${ROOT_DIR}/apps/macos/.build/dist"
APP_BUNDLE="${DIST_DIR}/${APP_NAME}.app"
INSTALL_DIR="${INSTALL_DIR:-${HOME}/Applications}"
FIXTURES_DIR="${ROOT_DIR}/protocol/fixtures"

echo "==> Building MacroDeckApp (${ENV_VALUE}, Swift ${SWIFT_CONFIG})..."
"${SWIFT_HELPER}" build -c "${SWIFT_CONFIG}" --product MacroDeckApp

BIN_DIR="$("${SWIFT_HELPER}" build -c "${SWIFT_CONFIG}" --show-bin-path)"
BINARY_PATH="${BIN_DIR}/MacroDeckApp"
[[ -x "${BINARY_PATH}" ]] || { echo "Error: Expected built binary at ${BINARY_PATH}" >&2; exit 1; }

echo "==> Assembling ${APP_BUNDLE}..."
rm -rf "${APP_BUNDLE}"
mkdir -p "${APP_BUNDLE}/Contents/MacOS" "${APP_BUNDLE}/Contents/Resources/fixtures"
cp "${BINARY_PATH}" "${APP_BUNDLE}/Contents/MacOS/MacroDeckApp"
chmod +x "${APP_BUNDLE}/Contents/MacOS/MacroDeckApp"

if [[ -d "${FIXTURES_DIR}" ]]; then
  cp "${FIXTURES_DIR}"/*.json "${APP_BUNDLE}/Contents/Resources/fixtures/"
fi

# Generate a crisp native macOS .icns icon (amber dial for prod, cyan dial + DEBUG pill for debug)
generate_icon() {
  local out_icns="$1" mode="$2" tmp_dir
  tmp_dir="$(mktemp -d)"
  trap 'rm -rf "${tmp_dir}"' RETURN

  cat > "${tmp_dir}/make_icon.swift" <<'SWIFT'
import CoreGraphics
import CoreText
import Foundation
import ImageIO
import UniformTypeIdentifiers

let outIcns = CommandLine.arguments[1]
let isDebug = CommandLine.arguments[2] == "debug"
let cs = CGColorSpaceCreateDeviceRGB()

func rgba(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat, _ a: CGFloat = 1) -> CGColor {
    CGColor(colorSpace: cs, components: [r, g, b, a])!
}

func circle(_ ctx: CGContext, _ center: CGPoint, _ radius: CGFloat, fill: CGColor? = nil, stroke: CGColor? = nil, lineWidth: CGFloat = 0) {
    if let fill {
        ctx.setFillColor(fill)
        ctx.addArc(center: center, radius: radius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.fillPath()
    }
    if let stroke {
        ctx.setStrokeColor(stroke)
        ctx.setLineWidth(lineWidth)
        ctx.addArc(center: center, radius: radius, startAngle: 0, endAngle: .pi * 2, clockwise: false)
        ctx.strokePath()
    }
}

func renderPNG(size: Int) -> Data {
    let ctx = CGContext(
        data: nil, width: size, height: size, bitsPerComponent: 8, bytesPerRow: 0,
        space: cs, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
    )!
    ctx.setAllowsAntialiasing(true)
    ctx.setShouldAntialias(true)
    let scale = CGFloat(size) / 1024.0
    ctx.scaleBy(x: scale, y: scale)

    let bgPath = CGPath(roundedRect: CGRect(x: 64, y: 64, width: 896, height: 896), cornerWidth: 200, cornerHeight: 200, transform: nil)
    ctx.addPath(bgPath)
    ctx.clip()

    let bgColors = isDebug ? [rgba(0.06, 0.11, 0.18), rgba(0.03, 0.05, 0.09)] : [rgba(0.13, 0.14, 0.18), rgba(0.05, 0.06, 0.08)]
    let gradient = CGGradient(colorsSpace: cs, colors: bgColors as CFArray, locations: [0, 1])!
    ctx.drawLinearGradient(gradient, start: CGPoint(x: 0, y: 1024), end: .zero, options: [])

    let accent = isDebug ? rgba(0.13, 0.83, 0.93) : rgba(0.96, 0.62, 0.04)
    let accentSoft = isDebug ? rgba(0.13, 0.83, 0.93, 0.25) : rgba(0.96, 0.62, 0.04, 0.25)
    let center = CGPoint(x: 512, y: isDebug ? 556 : 512)
    let outerR: CGFloat = isDebug ? 260 : 300
    let knobR: CGFloat = isDebug ? 160 : 185

    circle(ctx, center, outerR, stroke: accentSoft, lineWidth: 30)
    ctx.setStrokeColor(accent)
    ctx.setLineWidth(30)
    ctx.setLineCap(.round)
    ctx.addArc(center: center, radius: outerR, startAngle: .pi * 0.75, endAngle: -.pi * 0.15, clockwise: true)
    ctx.strokePath()

    circle(ctx, center, knobR, fill: rgba(0.16, 0.18, 0.23), stroke: rgba(1, 1, 1, 0.16), lineWidth: 8)
    let notch = CGPoint(x: center.x + cos(.pi * 0.30) * knobR * 0.58, y: center.y + sin(.pi * 0.30) * knobR * 0.58)
    circle(ctx, notch, 26, fill: accent)

    if isDebug {
        let pill = CGRect(x: 337, y: 120, width: 350, height: 108)
        let pillPath = CGPath(roundedRect: pill, cornerWidth: 54, cornerHeight: 54, transform: nil)
        ctx.setFillColor(accentSoft); ctx.addPath(pillPath); ctx.fillPath()
        ctx.setStrokeColor(accent); ctx.setLineWidth(6); ctx.addPath(pillPath); ctx.strokePath()

        let attrs: [CFString: Any] = [
            kCTFontAttributeName: CTFontCreateWithName("Menlo-Bold" as CFString, 62, nil),
            kCTForegroundColorAttributeName: accent
        ]
        let line = CTLineCreateWithAttributedString(CFAttributedStringCreate(nil, "DEBUG" as CFString, attrs as CFDictionary)!)
        let b = CTLineGetBoundsWithOptions(line, .useOpticalBounds)
        ctx.textPosition = CGPoint(x: pill.midX - b.width / 2 - b.origin.x, y: pill.midY - b.height / 2 - b.origin.y)
        CTLineDraw(line, ctx)
    }

    let out = NSMutableData()
    let dest = CGImageDestinationCreateWithData(out as CFMutableData, UTType.png.identifier as CFString, 1, nil)!
    CGImageDestinationAddImage(dest, ctx.makeImage()!, nil)
    CGImageDestinationFinalize(dest)
    return out as Data
}

let entries = [("icp4", 16), ("icp5", 32), ("icp6", 64), ("ic07", 128), ("ic08", 256), ("ic09", 512), ("ic10", 1024), ("ic11", 32), ("ic12", 64), ("ic13", 256), ("ic14", 512)]
var cache: [Int: Data] = [:]
var body = Data()
for (code, px) in entries {
    let png = cache[px] ?? { let d = renderPNG(size: px); cache[px] = d; return d }()
    body.append(code.data(using: .ascii)!)
    var len = UInt32(8 + png.count).bigEndian
    withUnsafeBytes(of: &len) { body.append(contentsOf: $0) }
    body.append(png)
}

var icns = Data("icns".utf8)
var total = UInt32(8 + body.count).bigEndian
withUnsafeBytes(of: &total) { icns.append(contentsOf: $0) }
icns.append(body)
try icns.write(to: URL(fileURLWithPath: outIcns), options: .atomic)
SWIFT

  if ! (CLANG_MODULE_CACHE_PATH="${MODULE_CACHE}" \
        swiftc -module-cache-path "${MODULE_CACHE}" "${tmp_dir}/make_icon.swift" -o "${tmp_dir}/make_icon" && \
        "${tmp_dir}/make_icon" "${out_icns}" "${mode}"); then
    echo "Warning: failed to generate AppIcon.icns; continuing without custom icon." >&2
  fi
}

generate_icon "${APP_BUNDLE}/Contents/Resources/AppIcon.icns" "${ENV_VALUE}"

cat > "${APP_BUNDLE}/Contents/Info.plist" <<EOF
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>CFBundleDevelopmentRegion</key>
	<string>en</string>
	<key>CFBundleDisplayName</key>
	<string>${APP_NAME}</string>
	<key>CFBundleExecutable</key>
	<string>MacroDeckApp</string>
	<key>CFBundleIconFile</key>
	<string>AppIcon</string>
	<key>CFBundleIdentifier</key>
	<string>${BUNDLE_ID}</string>
	<key>CFBundleInfoDictionaryVersion</key>
	<string>6.0</string>
	<key>CFBundleName</key>
	<string>${APP_NAME}</string>
	<key>CFBundlePackageType</key>
	<string>APPL</string>
	<key>CFBundleShortVersionString</key>
	<string>1.0.0</string>
	<key>CFBundleVersion</key>
	<string>1</string>
	<key>LSMinimumSystemVersion</key>
	<string>14.0</string>
	<key>LSUIElement</key>
	<true/>
	<key>NSHighResolutionCapable</key>
	<true/>
	<key>NSLocalNetworkUsageDescription</key>
	<string>Macro Deck discovers and connects to your mobile controller over your local Wi-Fi network.</string>
	<key>NSBonjourServices</key>
	<array>
		<string>_macrodeck._tcp</string>
	</array>
	<key>MacroDeckEnvironment</key>
	<string>${ENV_VALUE}</string>
	<key>MacroDeckPort</key>
	<integer>${PORT}</integer>
</dict>
</plist>
EOF

SIGN_IDENTITY="${CODESIGN_IDENTITY:-}"
if [[ -z "${SIGN_IDENTITY}" ]]; then
  SIGN_IDENTITY="$(security find-identity -v -p codesigning 2>/dev/null | awk -F'"' '/Apple Development|Developer ID Application/ { print $2; exit }' || true)"
fi

if [[ -n "${SIGN_IDENTITY}" ]]; then
  echo "==> Codesigning with identity: ${SIGN_IDENTITY}"
  codesign --force --deep --options runtime --sign "${SIGN_IDENTITY}" --identifier "${BUNDLE_ID}" "${APP_BUNDLE}" 2>/dev/null \
    || codesign --force --deep --sign "${SIGN_IDENTITY}" --identifier "${BUNDLE_ID}" "${APP_BUNDLE}"
else
  echo "==> Codesigning (ad-hoc, identifier ${BUNDLE_ID})"
  codesign --force --deep --sign - --identifier "${BUNDLE_ID}" "${APP_BUNDLE}"
fi

TARGET_APP="${APP_BUNDLE}"
if [[ "${DO_INSTALL}" -eq 1 ]]; then
  mkdir -p "${INSTALL_DIR}"
  TARGET_APP="${INSTALL_DIR}/${APP_NAME}.app"
  echo "==> Installing to ${TARGET_APP}..."
  osascript -e "tell application id \"${BUNDLE_ID}\" to quit" >/dev/null 2>&1 || true
  rm -rf "${TARGET_APP}"
  ditto "${APP_BUNDLE}" "${TARGET_APP}"
  echo "✅ Installed ${TARGET_APP} (env=${ENV_VALUE}, port=${PORT}, id=${BUNDLE_ID})"
else
  echo "✅ Built ${APP_BUNDLE} (env=${ENV_VALUE}, port=${PORT}, id=${BUNDLE_ID})"
fi

if [[ "${DO_OPEN}" -eq 1 ]]; then
  echo "==> Launching ${TARGET_APP}..."
  open "${TARGET_APP}"
fi
