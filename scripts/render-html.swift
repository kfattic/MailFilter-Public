// mailfilter-render-html-v1.swift | HTML file -> PNG with WebKit, off-screen (no window shown) | v1 | 2026-11-30
// Usage: swift mailfilter-render-html-v1.swift <in.html> <out.png> <width> [light|dark]
import AppKit
import WebKit

setvbuf(stdout, nil, _IOLBF, 0)
let a = CommandLine.arguments
let inURL = URL(fileURLWithPath: a[1])
let out = a[2]
let w = CGFloat(Double(a[3])!)
let dark = a.count > 4 && a[4] == "dark"

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)

final class Delegate: NSObject, WKNavigationDelegate {
    func webView(_ v: WKWebView, didFinish n: WKNavigation!) {
        v.evaluateJavaScript("document.documentElement.scrollHeight") { h, _ in
            let hh = CGFloat((h as? Double) ?? 600)
            v.frame.size.height = hh
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) {
                let cfg = WKSnapshotConfiguration()
                cfg.rect = CGRect(x: 0, y: 0, width: w, height: hh)
                v.takeSnapshot(with: cfg) { img, err in
                    guard let img,
                          let tiff = img.tiffRepresentation,
                          let rep = NSBitmapImageRep(data: tiff),
                          let png = rep.representation(using: .png, properties: [:]) else {
                        print("FAIL \(String(describing: err))")
                        exit(1)
                    }
                    try! png.write(to: URL(fileURLWithPath: out))
                    print(Int(hh))
                    exit(0)
                }
            }
        }
    }
}

let delegate = Delegate()
let view = WKWebView(frame: NSRect(x: 0, y: 0, width: w, height: 600))
view.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
view.setValue(false, forKey: "drawsBackground")
view.navigationDelegate = delegate

let win = NSWindow(
    contentRect: NSRect(x: -20000, y: -20000, width: w, height: 600),
    styleMask: [.borderless],
    backing: .buffered,
    defer: true
)
win.contentView = view
view.loadFileURL(inURL, allowingReadAccessTo: inURL.deletingLastPathComponent())
DispatchQueue.main.asyncAfter(deadline: .now() + 20) {
    print("FAIL timeout")
    exit(1)
}
app.run()
