// Checks whether our own overlay can be left out of a whole-display capture. Shows a small magenta square briefly.
// swiftc -O -swift-version 5 Scripts/OverlayCaptureProbe.swift -o .build/OverlayCaptureProbe && .build/OverlayCaptureProbe
import AppKit
import ScreenCaptureKit
func out(_ s: String) { print(s); fflush(stdout) }
@MainActor func run() async throws {
  guard CGPreflightScreenCaptureAccess() else { out("NO ACCESS"); return }
  let d = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true).displays[0]
  // counts magenta-ish pixels in the overlay's own rect, reading raw BGRA
  func hits(_ f: SCContentFilter) async throws -> String {
    let c = SCStreamConfiguration(); c.width = d.width; c.height = d.height; c.showsCursor = false
    let i = try await SCScreenshotManager.captureImage(contentFilter: f, configuration: c)
    let w = 120, h = 60; var buf = [UInt8](repeating: 0, count: w*h*4)
    let ctx = CGContext(data: &buf, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w*4, space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
    ctx.draw(i.cropping(to: CGRect(x: 600, y: 500, width: w, height: h))!, in: CGRect(x: 0, y: 0, width: w, height: h))
    var n = 0; for k in 0..<(w*h) where buf[k*4] > 180 && buf[k*4+1] < 110 && buf[k*4+2] > 180 { n += 1 }
    return "\(n*100/(w*h))%" }
  for (ln, level) in [("screenSaver", NSWindow.Level.screenSaver), ("popUpMenu", .popUpMenu), ("statusBar", .statusBar)] {
    let r = NSRect(x: 600, y: CGFloat(d.height)-560, width: 120, height: 60)
    let win = NSPanel(contentRect: r, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
    win.hidesOnDeactivate = false; win.isOpaque = true; win.backgroundColor = NSColor(srgbRed: 1, green: 0, blue: 1, alpha: 1)
    win.level = level; win.ignoresMouseEvents = true; win.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
    win.orderFrontRegardless(); win.display(); try await Task.sleep(for: .milliseconds(500))
    let now = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
    let me = now.applications.filter { $0.processID == getpid() }, mine = now.windows.filter { $0.windowID == CGWindowID(win.windowNumber) }
    let a = try await hits(SCContentFilter(display: d, excludingWindows: []))
    let b = try await hits(SCContentFilter(display: d, excludingWindows: mine))
    let c = try await hits(SCContentFilter(display: d, excludingApplications: me, exceptingWindows: []))
    win.sharingType = .none; try await Task.sleep(for: .milliseconds(300))
    let s = try await hits(SCContentFilter(display: d, excludingWindows: []))
    out("\(ln): control \(a) | exclude window(\(mine.count)) \(b) | exclude app(\(me.count)) \(c) | sharingType none \(s)")
    win.orderOut(nil) }
}
let app = NSApplication.shared; app.setActivationPolicy(.accessory)
Task { @MainActor in do { try await run() } catch { out("error \(error)") }; exit(0) }
app.run()
