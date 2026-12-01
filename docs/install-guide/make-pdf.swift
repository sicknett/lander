// Turns guide.html into the install guide PDF with WebKit's own printing, then writes a page
// number at the foot of every page but the first. Nothing to install: Swift and macOS only.
//
//   cd docs/install-guide && swiftc -O make-pdf.swift -o /tmp/make-pdf && /tmp/make-pdf
//   (or: swift make-pdf.swift)
//
// Writes ../Lander-Install-Guide.pdf next to this folder.
import AppKit
import PDFKit
import WebKit

let here = URL(fileURLWithPath: FileManager.default.currentDirectoryPath)
let html = here.appendingPathComponent("guide.html")
let output = here.deletingLastPathComponent().appendingPathComponent("Lander-Install-Guide.pdf")
let raw = here.appendingPathComponent(".guide-raw.pdf")

// A4. Letter is a little wider and shorter; these margins keep the content inside both.
let paper = NSSize(width: 595.28, height: 841.89)
let margins = (top: 48.0, bottom: 54.0, left: 46.0, right: 46.0)

@MainActor final class Maker: NSObject, WKNavigationDelegate {
    let web: WKWebView
    let window: NSWindow
    var finished: CheckedContinuation<Void, Never>?

    override init() {
        let width = paper.width - margins.left - margins.right
        web = WKWebView(frame: NSRect(x: 0, y: 0, width: width / 0.75, height: 1200))
        window = NSWindow(contentRect: web.frame, styleMask: [.borderless], backing: .buffered, defer: false)
        window.contentView = web
        window.setFrameOrigin(NSPoint(x: -6000, y: -6000))
        window.orderBack(nil)
        super.init()
        web.navigationDelegate = self
    }

    nonisolated func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        Task { @MainActor in self.finished?.resume(); self.finished = nil }
    }

    func run() async {
        await withCheckedContinuation { c in
            finished = c
            web.loadFileURL(html, allowingReadAccessTo: here)
        }
        // Let every picture decode before printing.
        for _ in 0..<50 {
            let ready = (try? await web.evaluateJavaScript("[...document.images].every(i => i.complete && i.naturalWidth > 0)")) as? Bool
            if ready == true { break }
            try? await Task.sleep(for: .milliseconds(100))
        }
        try? await Task.sleep(for: .milliseconds(300))

        let info = NSPrintInfo()
        info.paperSize = paper
        info.topMargin = margins.top
        info.bottomMargin = margins.bottom
        info.leftMargin = margins.left
        info.rightMargin = margins.right
        info.horizontalPagination = .fit
        info.verticalPagination = .automatic
        info.isHorizontallyCentered = false
        info.isVerticallyCentered = false
        info.jobDisposition = .save
        info.dictionary()[NSPrintInfo.AttributeKey.jobSavingURL] = raw

        let op = web.printOperation(with: info)
        op.showsPrintPanel = false
        op.showsProgressPanel = false
        op.view?.frame = web.bounds
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let done = Done { c.resume() }
            op.runModal(for: window, delegate: done, didRun: #selector(Done.printDone(_:success:context:)), contextInfo: nil)
            objc_setAssociatedObject(op, "done", done, .OBJC_ASSOCIATION_RETAIN)
        }
    }
}

final class Done: NSObject {
    let action: () -> Void
    init(_ action: @escaping () -> Void) { self.action = action }
    @objc func printDone(_ op: NSPrintOperation, success: Bool, context: UnsafeMutableRawPointer?) {
        if !success { print("printing failed") }
        action()
    }
}

/// Copies every page into the final PDF and writes "page N of M" at the foot of all but the cover.
func number() throws {
    guard let source = PDFDocument(url: raw), source.pageCount > 0 else { throw NSError(domain: "pdf", code: 1) }
    let data = NSMutableData()
    var box = CGRect(origin: .zero, size: paper)
    let meta = [kCGPDFContextTitle as String: "Install Lander", kCGPDFContextCreator as String: "Lander"] as CFDictionary
    guard let consumer = CGDataConsumer(data: data as CFMutableData),
          let ctx = CGContext(consumer: consumer, mediaBox: &box, meta) else { throw NSError(domain: "pdf", code: 2) }
    let attrs: [NSAttributedString.Key: Any] = [
        .font: NSFont.systemFont(ofSize: 8.5),
        .foregroundColor: NSColor(calibratedWhite: 0.55, alpha: 1),
    ]
    for i in 0..<source.pageCount {
        guard let page = source.page(at: i) else { continue }
        var media = page.bounds(for: .mediaBox)
        ctx.beginPage(mediaBox: &media)
        page.draw(with: .mediaBox, to: ctx)
        if i > 0 {
            NSGraphicsContext.saveGraphicsState()
            NSGraphicsContext.current = NSGraphicsContext(cgContext: ctx, flipped: false)
            let text = NSAttributedString(string: "Install Lander  \u{00B7}  page \(i + 1) of \(source.pageCount)", attributes: attrs)
            text.draw(at: NSPoint(x: media.midX - text.size().width / 2, y: 24))
            NSGraphicsContext.restoreGraphicsState()
        }
        ctx.endPage()
    }
    ctx.closePDF()
    try (data as Data).write(to: output)
    try? FileManager.default.removeItem(at: raw)
    print("wrote \(output.path), \(source.pageCount) pages")
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited)
Task { @MainActor in
    await Maker().run()
    do { try number() } catch { print("numbering failed: \(error)"); exit(1) }
    exit(0)
}
app.run()
