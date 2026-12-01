// Takes the guide's pictures of Lander's own pages. Runs a list of steps in one WebKit view:
// each step may run some JavaScript, wait, and save a picture of the page or of one element.
//
//   swiftc -O capture-dashboard.swift -o /tmp/capture && /tmp/capture steps.json images/
//
// steps.json: [{"url": "...", "js": "...", "wait": 1.5, "shot": "name.png", "selector": "css", "pad": 12}]
import AppKit
import WebKit

struct Step: Decodable {
    var url: String?
    var js: String?
    var wait: Double?
    var shot: String?
    var selector: String?
    var pad: Double?
    var width: Double?
    var maxHeight: Double?
    /// A CSS selector to wait for before the step's script runs.
    var waitFor: String?
}

let args = CommandLine.arguments
guard args.count == 3, let data = FileManager.default.contents(atPath: args[1]),
      let steps = try? JSONDecoder().decode([Step].self, from: data) else {
    print("usage: capture steps.json out-dir"); exit(2)
}
let outDir = URL(fileURLWithPath: args[2])

@MainActor final class Runner: NSObject, WKNavigationDelegate {
    let web: WKWebView
    let window: NSWindow
    var loaded: CheckedContinuation<Void, Never>?

    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: 1100, height: 900), configuration: config)
        window = NSWindow(contentRect: web.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = web
        window.setFrameOrigin(NSPoint(x: -5000, y: -5000))
        window.orderBack(nil)
        super.init()
        web.navigationDelegate = self
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in self.loaded?.resume(); self.loaded = nil }
    }

    func eval(_ js: String) async -> Any? {
        do {
            return try await web.callAsyncJavaScript(js, arguments: [:], in: nil, contentWorld: .page)
        } catch {
            print("script failed: \(error)")
            return nil
        }
    }

    func run(_ steps: [Step]) async {
        for step in steps {
            if let w = step.width {
                var f = window.frame; f.size.width = w; window.setFrame(f, display: true)
                web.frame = NSRect(origin: .zero, size: f.size)
            }
            if let url = step.url.flatMap(URL.init(string:)) {
                await withCheckedContinuation { c in loaded = c; web.load(URLRequest(url: url)) }
            }
            if let sel = step.waitFor {
                _ = await eval("for (let i = 0; i < 150; i++) { if (document.querySelector(\(String(reflecting: sel)))) return true; await new Promise(r => setTimeout(r, 100)); } return false")
            }
            if let js = step.js { _ = await eval(js) }
            try? await Task.sleep(for: .seconds(step.wait ?? 0.8))
            guard let shot = step.shot else { continue }
            // Grow the view to the whole page so nothing is cut off.
            let height = (await eval("return document.documentElement.scrollHeight") as? Double) ?? 900
            var f = window.frame; f.size.height = max(400, height); window.setFrame(f, display: true)
            web.frame = NSRect(origin: .zero, size: f.size)
            try? await Task.sleep(for: .seconds(0.4))
            var rect = web.bounds
            if let sel = step.selector {
                let js = "const r = document.querySelector(\(String(reflecting: sel))).getBoundingClientRect(); return [r.x, r.y + window.scrollY, r.width, r.height]"
                if let r = await eval(js) as? [Double], r.count == 4 {
                    let pad = step.pad ?? 12
                    rect = NSRect(x: r[0] - pad, y: r[1] - pad, width: r[2] + 2 * pad, height: r[3] + 2 * pad).intersection(web.bounds)
                }
            }
            if let m = step.maxHeight, rect.height > m { rect.size.height = m }
            let conf = WKSnapshotConfiguration()
            conf.rect = rect
            conf.snapshotWidth = NSNumber(value: Double(rect.width))
            do {
                let image = try await web.takeSnapshot(configuration: conf)
                guard let tiff = image.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff),
                      let png = rep.representation(using: .png, properties: [:]) else { continue }
                try png.write(to: outDir.appendingPathComponent(shot))
                print("saved \(shot) \(Int(rect.width))x\(Int(rect.height))")
            } catch {
                print("snapshot failed for \(shot): \(error)")
            }
        }
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
Task { @MainActor in
    await Runner().run(steps)
    exit(0)
}
app.run()
