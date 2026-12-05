#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."

SVG="assets/icon.svg"
OUT="assets/AppIcon.icns"
TMP_DIR="$(mktemp -d)"
trap 'rm -rf "$TMP_DIR"' EXIT

MASTER="$TMP_DIR/master.png"
ICONSET="$TMP_DIR/AppIcon.iconset"
mkdir -p "$ICONSET"

swift - "$SVG" "$MASTER" <<'SWIFT'
import AppKit
import WebKit

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)

let svgPath = CommandLine.arguments[1]
let outPath = CommandLine.arguments[2]
let svg = try String(contentsOfFile: svgPath, encoding: .utf8)

// Apple HIG macOS icon grid: 824x824 squircle centered in 1024x1024 canvas with soft drop shadow.
let html = """
<!DOCTYPE html>
<html>
<head>
<style>
  html, body {
    margin: 0; padding: 0; width: 1024px; height: 1024px;
    background: transparent; overflow: hidden;
    display: flex; align-items: center; justify-content: center;
  }
  .wrap {
    width: 824px; height: 824px;
    filter: drop-shadow(0 28px 34px rgba(0, 0, 0, 0.36)) drop-shadow(0 6px 12px rgba(0, 0, 0, 0.22));
  }
  svg { width: 100%; height: 100%; display: block; }
</style>
</head>
<body><div class="wrap">\(svg)</div></body>
</html>
"""

final class Delegate: NSObject, WKNavigationDelegate {
    let outPath: String
    init(outPath: String) { self.outPath = outPath }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let config = WKSnapshotConfiguration()
        config.rect = CGRect(x: 0, y: 0, width: 1024, height: 1024)
        config.snapshotWidth = 1024
        webView.takeSnapshot(with: config) { image, error in
            if let error {
                fputs("Error rendering icon: \(error)\n", stderr)
                exit(1)
            }
            guard let image,
                  let tiff = image.tiffRepresentation,
                  let rep = NSBitmapImageRep(data: tiff),
                  let png = rep.representation(using: .png, properties: [:]) else {
                fputs("Failed to encode PNG\n", stderr)
                exit(1)
            }
            do {
                try png.write(to: URL(fileURLWithPath: self.outPath))
                exit(0)
            } catch {
                fputs("Failed to write PNG: \(error)\n", stderr)
                exit(1)
            }
        }
    }
}

let webView = WKWebView(frame: CGRect(x: 0, y: 0, width: 1024, height: 1024))
webView.setValue(false, forKey: "drawsBackground")
let delegate = Delegate(outPath: outPath)
webView.navigationDelegate = delegate
webView.loadHTMLString(html, baseURL: nil)
RunLoop.main.run(until: Date(timeIntervalSinceNow: 15))
fputs("Timed out rendering icon\n", stderr)
exit(1)
SWIFT

render_size() {
    local px="$1"
    local name="$2"
    sips -z "$px" "$px" "$MASTER" --out "$ICONSET/$name" >/dev/null
}

render_size 16   icon_16x16.png
render_size 32   icon_16x16@2x.png
render_size 32   icon_32x32.png
render_size 64   icon_32x32@2x.png
render_size 128  icon_128x128.png
render_size 256  icon_128x128@2x.png
render_size 256  icon_256x256.png
render_size 512  icon_256x256@2x.png
render_size 512  icon_512x512.png
render_size 1024 icon_512x512@2x.png

iconutil -c icns "$ICONSET" -o "$OUT"
echo "$OUT"
