// Measures whole-display capture cost. Frames stay in memory and are discarded. Never asks for access.
// swiftc -O -swift-version 5 Scripts/DisplayCaptureProbe.swift -o .build/DisplayCaptureProbe && .build/DisplayCaptureProbe
import AppKit
import ScreenCaptureKit
import CoreImage
import ImageIO
import UniformTypeIdentifiers

func out(_ s: String) { print(s); fflush(stdout) }
func selfCPU() -> Double { var r = rusage(); getrusage(RUSAGE_SELF, &r)
  return Double(r.ru_utime.tv_sec)+Double(r.ru_utime.tv_usec)/1e6+Double(r.ru_stime.tv_sec)+Double(r.ru_stime.tv_usec)/1e6 }
func procCPU(_ name: String) -> Double {   // cumulative CPU seconds from ps
  let p = Process(); p.executableURL = URL(fileURLWithPath: "/bin/ps"); p.arguments = ["-Axo","time=,comm="]
  let pipe = Pipe(); p.standardOutput = pipe; try? p.run()
  let d = pipe.fileHandleForReading.readDataToEndOfFile(); p.waitUntilExit()
  var total = 0.0
  for l in String(decoding: d, as: UTF8.self).split(separator: "\n") where l.hasSuffix("/"+name) {
    let t = l.split(separator: " ")[0].split(separator: ":").compactMap { Double($0) }
    total += t.reduce(0) { $0*60+$1 } }
  return total }

final class Sink: NSObject, SCStreamOutput, SCStreamDelegate {
  var complete = 0, idle = 0, other = 0, changed = 0
  var first: Double?, last = CACurrentMediaTime(), start = CACurrentMediaTime(), maxGap = 0.0, gridMs = [Double]()
  var prev = [UInt8](), latest: CVPixelBuffer?
  func stream(_ s: SCStream, didStopWithError e: Error) { out("stream stopped: \(e)") }
  func stream(_ s: SCStream, didOutputSampleBuffer b: CMSampleBuffer, of type: SCStreamOutputType) {
    let now = CACurrentMediaTime(); maxGap = max(maxGap, now-last); last = now
    guard let a = (CMSampleBufferGetSampleAttachmentsArray(b, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
      let raw = a[.status] as? Int, let st = SCFrameStatus(rawValue: raw) else { other += 1; return }
    if st == .idle { idle += 1; return }
    guard st == .complete, let px = b.imageBuffer else { other += 1; return }
    complete += 1; if first == nil { first = now-start }
    let t = CACurrentMediaTime()
    CVPixelBufferLockBaseAddress(px, .readOnly)
    let w = CVPixelBufferGetWidth(px), h = CVPixelBufferGetHeight(px), r = CVPixelBufferGetBytesPerRow(px)
    let p = CVPixelBufferGetBaseAddress(px)!.assumingMemoryBound(to: UInt8.self)
    var g = [UInt8](); g.reserveCapacity(w/8*h/8)
    var y = 4; while y < h { var x = 4; while x < w { g.append(p[y*r+x*4+1]); x += 8 }; y += 8 }
    CVPixelBufferUnlockBaseAddress(px, .readOnly)
    if prev.count == g.count { var n = 0; for i in g.indices where abs(Int(g[i])-Int(prev[i])) > 12 { n += 1 }
      if Double(n)/Double(g.count) > 0.0005 { changed += 1; prev = g } } else { changed += 1; prev = g }
    gridMs.append((CACurrentMediaTime()-t)*1000); latest = px }
}
func med(_ a: [Double]) -> Double { a.isEmpty ? -1 : a.sorted()[a.count/2] }

@MainActor func run() async throws {
  guard CGPreflightScreenCaptureAccess() else { out("NO SCREEN ACCESS; stopping without asking"); return }
  let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
  let d = content.displays[0]
  out("displays \(content.displays.count), size \(d.width)x\(d.height), scale \(NSScreen.main!.backingScaleFactor)")
  let ws0 = procCPU("WindowServer"), rp0 = procCPU("replayd"); try await Task.sleep(for: .seconds(8))
  out(String(format: "baseline 8s: WindowServer %.1f%% replayd %.1f%%", (procCPU("WindowServer")-ws0)/8*100, (procCPU("replayd")-rp0)/8*100))
  var keep: CVPixelBuffer?
  for (name, w, h, fps) in [("native 30fps", d.width, d.height, 30), ("2215x927 30fps", 2215, 927, 30), ("native 4fps", d.width, d.height, 4)] {
    let c = SCStreamConfiguration(); c.width = w; c.height = h; c.pixelFormat = kCVPixelFormatType_32BGRA
    c.minimumFrameInterval = CMTime(value: 1, timescale: CMTimeScale(fps)); c.showsCursor = false; c.queueDepth = 4
    let s = Sink(); let st = SCStream(filter: SCContentFilter(display: d, excludingWindows: []), configuration: c, delegate: s)
    try st.addStreamOutput(s, type: .screen, sampleHandlerQueue: DispatchQueue(label: "f"))
    let cpu = selfCPU(), ws = procCPU("WindowServer"), rp = procCPU("replayd"); s.start = CACurrentMediaTime(); s.last = s.start
    try await st.startCapture(); try await Task.sleep(for: .seconds(9))
    let el = CACurrentMediaTime()-s.start
    out(String(format: "%@: first %.0fms complete %d idle %d other %d changed %d maxGap %.0fms | self %.1f%% WindowServer %.1f%% replayd %.1f%% | grid diff median %.2fms", name, (s.first ?? -1)*1000, s.complete, s.idle, s.other, s.changed, s.maxGap*1000, (selfCPU()-cpu)/el*100, (procCPU("WindowServer")-ws)/el*100, (procCPU("replayd")-rp)/el*100, med(s.gridMs)))
    try await st.stopCapture(); if w == d.width, keep == nil { keep = s.latest } }
  if let px = keep { let ctx = CIContext(); var ms = [Double](), size = 0, pms = [Double](), psize = 0
    let img = CIImage(cvPixelBuffer: px).transformed(by: CGAffineTransform(scaleX: 2215.0/3440, y: 927.0/1440))
    for _ in 0..<10 { let t = CACurrentMediaTime()
      let j = ctx.jpegRepresentation(of: img, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.7])!
      ms.append((CACurrentMediaTime()-t)*1000); size = j.count
      let t2 = CACurrentMediaTime(); let crop = CIImage(cvPixelBuffer: px).cropped(to: CGRect(x: 1200, y: 400, width: 1024, height: 768))
      let q = ctx.jpegRepresentation(of: crop, colorSpace: CGColorSpace(name: CGColorSpace.sRGB)!, options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: 0.8])!
      pms.append((CACurrentMediaTime()-t2)*1000); psize = q.count }
    out(String(format: "full view 2215x927 jpeg: median %.1fms %dKB | native 1024x768 crop: median %.1fms %dKB", med(ms), size/1024, med(pms), psize/1024)) }
}
let app = NSApplication.shared; app.setActivationPolicy(.accessory)
Task { @MainActor in do { try await run() } catch { out("error \(error)") }; exit(0) }
app.run()
