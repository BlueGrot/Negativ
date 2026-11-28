import SwiftUI
import AppKit

@main
struct NegativApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @ObservedObject private var app = AppModel.shared

    init() {
        // Headless tools:
        //   Negativ --render <file> <out-folder> [tiff] [--autocrop]   export with the roll's settings
        //   Negativ --detect <files…>   detected frame rect and tilt per file
        //   Negativ --split <files…>    every frame found per file
        let a = CommandLine.arguments
        func fmt(_ r: NormRect) -> String { String(format: "%.4f %.4f %.4f %.4f", r.x, r.y, r.w, r.h) }
        //   Negativ --capture <out-folder> [count]   take pictures with a tethered Sony camera
        if let i = a.firstIndex(of: "--capture"), a.count > i + 1 {
            let dest = URL(fileURLWithPath: a[i + 1])
            let count = a.count > i + 2 ? Int(a[i + 2]) ?? 1 : 1
            let tether = SonyTether()
            Task {
                let start = Date()
                while !tether.isReady {
                    if Date().timeIntervalSince(start) > 15 { print("no camera:", tether.status); exit(1) }
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                print("camera:", tether.cameraName ?? "?")
                for _ in 0..<count {
                    let t = Date()
                    do {
                        for shot in try await tether.capture() {
                            try shot.data.write(to: dest.appendingPathComponent(shot.name))
                            print(shot.name, shot.data.count, String(format: "%.1f s", Date().timeIntervalSince(t)))
                        }
                    } catch { print("failed:", error.localizedDescription); exit(1) }
                }
                exit(0)
            }
            RunLoop.main.run()
        }
        //   Negativ --liveview <out-folder> [frames] [ratio]   live view rate; saves the last frame
        if let i = a.firstIndex(of: "--liveview"), a.count > i + 1 {
            let dest = URL(fileURLWithPath: a[i + 1])
            let count = a.count > i + 2 ? Int(a[i + 2]) ?? 30 : 30
            let ratio = a.count > i + 3 ? Int(a[i + 3]) ?? 0 : 0
            let tether = SonyTether()
            Task {
                let start = Date()
                while !tether.isReady {
                    if Date().timeIntervalSince(start) > 15 { print("no camera:", tether.status); exit(1) }
                    try? await Task.sleep(nanoseconds: 100_000_000)
                }
                if ratio > 0 { await tether.setMagnifier(ratio, at: CGPoint(x: 0.5, y: 0.5)); try? await Task.sleep(nanoseconds: 500_000_000) }
                var got = 0, last: Data?
                let t = Date()
                while got < count {
                    if let j = try? await tether.liveViewJPEG() { got += 1; last = j }
                    if Date().timeIntervalSince(t) > 20 { break }
                }
                let dt = Date().timeIntervalSince(t)
                print(String(format: "%d frames in %.2f s = %.1f fps, %d bytes", got, dt, Double(got) / dt, last?.count ?? 0))
                if let last { try? last.write(to: dest.appendingPathComponent("liveview-\(ratio).jpg")) }
                if ratio > 0 { await tether.setMagnifier(0, at: CGPoint(x: 0.5, y: 0.5)) }
                exit(0)
            }
            RunLoop.main.run()
        }
        //   Negativ --dump <raw> <out-folder> <grid-width> [--reference]
        //   Lab: writes the frame's decode (with its roll settings' geometry, cropped) as raw float
        //   RGB (<name>.f32 + .json). With --reference: a reference picture (JPEG, HEIC, TIFF or a
        //   camera raw as shot), whole and decoded as a positive.
        if let i = a.firstIndex(of: "--dump"), a.count > i + 3 {
            let url = URL(fileURLWithPath: a[i + 1]), out = URL(fileURLWithPath: a[i + 2])
            let s = a.contains("--reference") ? EditSettings(mode: .positive)
                : RollStore(folder: url.deletingLastPathComponent()).settings(for: FrameRef(url: url))
            guard let img = Pipeline.loadPreview(url, settings: s, maxDim: CGFloat(Double(a[i + 3]) ?? 1200)) else { print("decode failed"); exit(1) }
            let W = img.width, H = img.height
            let x0 = max(0, Int(s.crop.x * Double(W))), x1 = min(W, Int((s.crop.x + s.crop.w) * Double(W)))
            let y0 = max(0, Int(s.crop.y * Double(H))), y1 = min(H, Int((s.crop.y + s.crop.h) * Double(H)))
            var rgb: [Float] = []
            rgb.reserveCapacity((x1 - x0) * (y1 - y0) * 3)
            for y in y0..<y1 { for x in x0..<x1 { for c in 0..<3 { rgb.append(img.pixels[(y * W + x) * 4 + c]) } } }
            let name = url.deletingPathExtension().lastPathComponent
            try? rgb.withUnsafeBytes { Data($0) }.write(to: out.appendingPathComponent(name + ".f32"))
            try? "{\"w\": \(x1 - x0), \"h\": \(y1 - y0)}".write(to: out.appendingPathComponent(name + ".json"), atomically: true, encoding: .utf8)
            print(name, x1 - x0, y1 - y0)
            exit(0)
        }
        //   Negativ --pair <negative> <print> <out-folder> <grid-width>
        //   Lab: writes the negative (colour-negative decode and camera decode), the print, and
        //   Negativ's current inversion as raw float RGB (.f32, with a .json of its size).
        if let i = a.firstIndex(of: "--pair"), a.count > i + 4 {
            let neg = URL(fileURLWithPath: a[i + 1]), prt = URL(fileURLWithPath: a[i + 2])
            let out = URL(fileURLWithPath: a[i + 3])
            let grid = CGFloat(Double(a[i + 4]) ?? 1200)
            func write(_ img: LinearImage, _ name: String) {
                var rgb = [Float](repeating: 0, count: img.width * img.height * 3)
                for p in 0..<(img.width * img.height) { for c in 0..<3 { rgb[p * 3 + c] = img.pixels[p * 4 + c] } }
                try? rgb.withUnsafeBytes { Data($0) }.write(to: out.appendingPathComponent(name + ".f32"))
                try? "{\"w\": \(img.width), \"h\": \(img.height)}".write(to: out.appendingPathComponent(name + ".json"), atomically: true, encoding: .utf8)
                print(name, img.width, img.height)
            }
            let cn = EditSettings(mode: .colorNegative)
            guard let negCN = Pipeline.loadPreview(neg, settings: cn, maxDim: grid),
                  let negCam = Pipeline.loadPreview(neg, settings: EditSettings(mode: .positive), maxDim: grid),
                  let print_ = Pipeline.loadPreview(prt, settings: EditSettings(mode: .positive), maxDim: 1600) else { print("decode failed"); exit(1) }
            write(negCN, "neg2000K")
            write(negCam, "negCamera")
            write(print_, "print")
            // Negativ as it is today (auto levels over the frame, default tone).
            let levels = Processor.analyze(negCN, settings: cn)
            let p = ToneParams(settings: cn, levels: levels)
            var inv = negCN.pixels
            negCN.pixels.withUnsafeBufferPointer { src in
                for px in 0..<(negCN.width * negCN.height) {
                    let v = Processor.pixel(src.baseAddress! + px * 4, p, negative: false)
                    // back to linear for comparison
                    func lin(_ x: Float) -> Float { x <= 0.04045 ? x / 12.92 : powf((x + 0.055) / 1.055, 2.4) }
                    inv[px * 4] = lin(v.x); inv[px * 4 + 1] = lin(v.y); inv[px * 4 + 2] = lin(v.z)
                }
            }
            write(LinearImage(width: negCN.width, height: negCN.height, pixels: inv), "negativ")
            print("levels", levels.array)
            exit(0)
        }
        if let i = a.firstIndex(of: "--detect") {
            for path in a[(i + 1)...] {
                let url = URL(fileURLWithPath: path)
                let d = Pipeline.loadPreview(url, settings: EditSettings(), maxDim: 1200).flatMap { FrameDetector.detect($0) }
                print(url.lastPathComponent, d.map { fmt($0.rect) + String(format: " tilt %+.2f", $0.tilt) } ?? "none")
            }
            exit(0)
        }
        if let i = a.firstIndex(of: "--split") {
            for path in a[(i + 1)...] {
                let url = URL(fileURLWithPath: path)
                let rects = Pipeline.loadPreview(url, settings: EditSettings(), maxDim: 1200).map(FrameDetector.detectAll) ?? []
                print(url.lastPathComponent, rects.isEmpty ? "none" : rects.map(fmt).joined(separator: " | "))
            }
            exit(0)
        }
        //   Negativ --sheet <file> <out-folder>   find every frame on a sheet and export each
        if let i = a.firstIndex(of: "--sheet"), a.count > i + 2 {
            let input = URL(fileURLWithPath: a[i + 1])
            let opts = ExportOptions(format: .jpeg, longEdge: 1200, dest: URL(fileURLWithPath: a[i + 2]))
            let base = RollStore(folder: input.deletingLastPathComponent()).settings(for: FrameRef(url: input))
            let frames = Pipeline.decodePreview(input).map { FrameDetector.detectSheet(source: $0, settings: base) } ?? []
            print(input.lastPathComponent, frames.count, "frames")
            for (n, f) in frames.enumerated() {
                var s = base
                s.straighten = f.straighten
                s.crop = f.crop
                print(String(format: "  %2d  straighten %+.2f  crop %@", n + 1, f.straighten, fmt(f.crop)))
                _ = try? Exporter.export(input, name: "\(input.deletingPathExtension().lastPathComponent)-\(n + 1)", settings: s, options: opts)
            }
            exit(0)
        }
        //   Negativ --levels <files…>   levels and density percentiles of the auto-cropped frame
        if let i = a.firstIndex(of: "--defaults"), i + 1 < a.count {
            // Default settings a roll's never-edited scans get on opening (film edge, B&W detection)
            let roll = RollStore(folder: URL(fileURLWithPath: a[i + 1]))
            let q = OperationQueue(); q.maxConcurrentOperationCount = 4
            roll.detectDefaults(queue: q)
            while roll.isReadingEdges { RunLoop.main.run(until: Date().addingTimeInterval(0.2)) }
            roll.save()
            for f in roll.frames {
                let s = roll.settings(for: f), e = roll.edge(for: f)
                print("\(f.displayName)\t\(s.mode.rawValue)\t\(s.mode == .colorNegative ? s.film : "-")\tflip \(s.flipH)\tframe \(e?.frameNumber ?? "-")\tedge \(e?.stock?.label ?? "-")")
            }
            exit(0)
        }
        if let i = a.firstIndex(of: "--edge") {
            // What the film edge says: stock, frame number, whether the strip lies mirrored
            for path in a[(i + 1)...] {
                let url = URL(fileURLWithPath: path)
                guard let r = EdgeReader.read(url) else { print("\(url.lastPathComponent): unreadable"); continue }
                let stock = r.stock.map { "\($0.label) (\($0.mode.rawValue)\($0.film.map { ", " + $0 } ?? ""))" } ?? "-"
                let mir = r.mirrored.map { $0 ? "mirrored" : "plain" } ?? "-"
                let orange = EdgeReader.filmOrange(url).map { String(format: "%.2f", $0) } ?? "-"
                print("\(url.lastPathComponent)\tstock: \(stock)\tframe: \(r.frameNumber ?? "-")\t\(mir)\torange \(orange)")
                if ProcessInfo.processInfo.environment["EDGE_TEXT"] != nil { print("   ", r.text.joined(separator: " | ")) }
            }
            exit(0)
        }
        if let i = a.firstIndex(of: "--levels") {
            for path in a[(i + 1)...] {
                let url = URL(fileURLWithPath: path)
                guard let src = Pipeline.decodePreview(url, maxDim: 1200, colourNegative: true) else { continue }
                var s = EditSettings()
                if let r = AutoCrop.run(source: src, settings: s) { s.straighten = r.straighten; s.crop = r.crop }
                let lin = Pipeline.renderLinear(Pipeline.applyGeometry(src, s))
                let lv = Processor.analyze(lin, settings: s)
                var dens: [[Float]] = [[], [], []]
                let c = s.crop.inset(by: 0.03)
                for y in stride(from: Int(c.y * Double(lin.height)), to: Int((c.y + c.h) * Double(lin.height)), by: 2) {
                    for x in stride(from: Int(c.x * Double(lin.width)), to: Int((c.x + c.w) * Double(lin.width)), by: 2) {
                        let k = (y * lin.width + x) * 4
                        for ch in 0..<3 { dens[ch].append(-log10f(max(lin.pixels[k + ch], 1e-5))) }
                    }
                }
                func pct(_ v: [Float], _ q: Double) -> Float { let s = v.sorted(); return s[min(s.count - 1, Int(Double(s.count) * q))] }
                print(url.lastPathComponent, String(format: "lo %.3f %.3f %.3f  hi %.3f %.3f %.3f  span %.3f %.3f %.3f",
                                                    lv.lo.x, lv.lo.y, lv.lo.z, lv.hi.x, lv.hi.y, lv.hi.z,
                                                    lv.hi.x - lv.lo.x, lv.hi.y - lv.lo.y, lv.hi.z - lv.lo.z))
                for q in [0.002, 0.05, 0.25, 0.5, 0.75, 0.95, 0.998] {
                    print(String(format: "   p%5.1f  %.3f %.3f %.3f", q * 100, pct(dens[0], q), pct(dens[1], q), pct(dens[2], q)))
                }
            }
            exit(0)
        }
        //   Negativ --overlay <out-folder> <files…>   auto crop drawn on the straightened scan
        //   (two passes as in the app: frames off the roll's perforation offset are placed again)
        if let i = a.firstIndex(of: "--overlay"), a.count > i + 2 {
            let dest = URL(fileURLWithPath: a[i + 1])
            let urls = a[(i + 2)...].map { URL(fileURLWithPath: $0) }
            let rollSettings = urls.map { RollStore(folder: $0.deletingLastPathComponent()).settings(for: FrameRef(url: $0)) }
            let sources = zip(urls, rollSettings).map { Pipeline.decodePreview($0, maxDim: 1200, colourNegative: $1.mode == .colorNegative) }
            var results = zip(urls, sources).map { _, src in src.flatMap { AutoCrop.run(source: $0, settings: EditSettings()) } }
            if let offset = AutoCrop.rollOffset(results.compactMap { $0 }) {
                print(String(format: "roll: frames start %.2f pitch past a hole", offset))
                for k in results.indices {
                    guard let r = results[k], AutoCrop.disagrees(r, with: offset), let src = sources[k] else { continue }
                    print("  placed again:", urls[k].lastPathComponent, String(format: "(was %.2f)", r.offset ?? -1))
                    results[k] = AutoCrop.run(source: src, settings: EditSettings(), offset: offset)
                }
            }
            for (k, url) in urls.enumerated() {
                guard let src = sources[k] else { continue }
                var s = EditSettings()
                let r = results[k]
                if let r { s.straighten = r.straighten }
                let lin = Pipeline.renderLinear(Pipeline.applyGeometry(src, s))
                var px = [UInt8](repeating: 255, count: lin.width * lin.height * 4)
                for j in 0..<(lin.width * lin.height) {
                    for c in 0..<3 { px[j * 4 + c] = UInt8(min(1, Processor.srgbEncode(lin.pixels[j * 4 + c])) * 255) }
                }
                if let c = r?.crop {
                    let x0 = Int(c.x * Double(lin.width)), x1 = Int((c.x + c.w) * Double(lin.width)) - 1
                    let y0 = Int(c.y * Double(lin.height)), y1 = Int((c.y + c.h) * Double(lin.height)) - 1
                    func dot(_ x: Int, _ y: Int) {
                        guard x >= 0, y >= 0, x < lin.width, y < lin.height else { return }
                        let k = (y * lin.width + x) * 4
                        px[k] = 0; px[k + 1] = 255; px[k + 2] = 0
                    }
                    for t in 0..<3 {
                        for x in x0...max(x0, x1) { dot(x, y0 + t); dot(x, y1 - t) }
                        for y in y0...max(y0, y1) { dot(x0 + t, y); dot(x1 - t, y) }
                    }
                }
                print(url.lastPathComponent, r.map { String(format: "straighten %+.2f crop %@", $0.straighten, fmt($0.crop)) } ?? "none")
                if let cg = Processor.makeCGImage8(px, w: lin.width, h: lin.height),
                   let d = CGImageDestinationCreateWithURL(dest.appendingPathComponent(url.deletingPathExtension().lastPathComponent + ".jpg") as CFURL,
                                                           "public.jpeg" as CFString, 1, nil) {
                    CGImageDestinationAddImage(d, cg, nil)
                    CGImageDestinationFinalize(d)
                }
            }
            exit(0)
        }
        if let i = a.firstIndex(of: "--render"), a.count > i + 2 {
            let input = URL(fileURLWithPath: a[i + 1])
            let format: ExportOptions.Format = a.contains("tiff") ? .tiff16 : .jpeg
            let opts = ExportOptions(format: format, dest: URL(fileURLWithPath: a[i + 2]))
            var settings = RollStore(folder: input.deletingLastPathComponent()).settings(for: FrameRef(url: input))
            if let f = a.firstIndex(of: "--film"), a.count > f + 1 { settings.film = a[f + 1] }
            if a.contains("--autocrop"), let src = Pipeline.decodePreview(input, maxDim: 1200, colourNegative: settings.mode == .colorNegative),
               let r = AutoCrop.run(source: src, settings: settings) {
                settings.straighten = r.straighten
                settings.crop = r.crop
            }
            do {
                print(try Exporter.export(input, settings: settings, options: opts).path)
                exit(0)
            } catch {
                FileHandle.standardError.write("\(error.localizedDescription)\n".data(using: .utf8)!)
                exit(1)
            }
        }
    }

    var body: some Scene {
        Window("Negativ", id: "main") {
            ContentView()
                .environmentObject(app)
                .environmentObject(app.editor)
                .environmentObject(app.tether)
                .preferredColorScheme(.dark)
                .frame(minWidth: 1060, minHeight: 680)
        }
        .commands { NegativCommands(app: app) }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
    /// Finder "Open With", or files dropped on the Dock icon.
    func application(_ application: NSApplication, open urls: [URL]) {
        AppModel.shared.open(urls)
    }
    func applicationWillTerminate(_ notification: Notification) { AppModel.shared.roll?.save() }
}

struct NegativCommands: Commands {
    @ObservedObject var app: AppModel

    var body: some Commands {
        CommandGroup(replacing: .newItem) {
            Button("Import from Folder…") { app.importFromFolder() }
                .keyboardShortcut("i", modifiers: [.command, .shift])
            Button("Open…") { app.openFiles() }
                .keyboardShortcut("o")
            Divider()
            Button("Take Picture with Camera  (Space)") { app.captureFromCamera() }
            Toggle("Auto Crop New Pictures", isOn: $app.autoCropCaptures)
            Divider()
            Button("Choose Library Folder…") { app.chooseLibraryRoot() }
            Divider()
            Button("Export…") { app.showExport = true }
                .keyboardShortcut("e")
                .disabled(app.roll == nil)
        }
        CommandGroup(replacing: .undoRedo) {
            Button("Undo") {
                if let text = NSApp.keyWindow?.firstResponder as? NSText { text.undoManager?.undo() } else { app.editor.undo() }
            }
            .keyboardShortcut("z")
            Button("Redo") {
                if let text = NSApp.keyWindow?.firstResponder as? NSText { text.undoManager?.redo() } else { app.editor.redo() }
            }
            .keyboardShortcut("z", modifiers: [.command, .shift])
        }
        CommandGroup(after: .pasteboard) {
            Button("Select All Frames  (⌘A)") { app.selectAll() }
        }
        CommandMenu("Frame") {
            Button("Rotate Left") { app.editor.rotate(clockwise: false) }.keyboardShortcut("[")
            Button("Rotate Right") { app.editor.rotate(clockwise: true) }.keyboardShortcut("]")
            Button("Flip Horizontal") { app.editor.flip() }.keyboardShortcut("f", modifiers: [.command, .option])
            Divider()
            Button("Crop  (C)") { app.editor.tool = app.editor.tool == .crop ? .none : .crop }
            Button("Reset Crop  (R)") { app.editor.resetCrop() }
            Button("Auto Crop and Straighten  (A)") { app.autoCropSelection() }
            Button("Split into Frames") { app.splitCurrentIntoFrames() }.keyboardShortcut("k", modifiers: [.command, .shift])
            Button("Duplicate as Virtual Copy") { app.duplicateCurrent() }.keyboardShortcut("d")
            Button("Remove Virtual Copy") { if let c = app.current { app.removeCopy(c) } }
                .disabled((app.current?.copy ?? 0) == 0)
            Button("Pick Film Base  (B)") { app.editor.tool = .pickBase }
            Button("Pick Neutral  (W)") { app.editor.tool = .pickNeutral }
            Button("Show Negative  (N)") { app.editor.showNegative.toggle() }
            Button("Invert: Negative / Positive  (I)") { app.editor.toggleInversion() }
            Divider()
            Button("Copy Settings") { app.copySettings() }.keyboardShortcut("c", modifiers: [.command, .shift])
            Button("Paste Settings") { app.pasteSettings() }.keyboardShortcut("v", modifiers: [.command, .shift])
                .disabled(app.clipboard == nil)
            Button("Sync Settings to Selection") { app.syncToSelection() }.keyboardShortcut("s", modifiers: [.command, .shift])
            Button("Sync Settings to Whole Roll") { app.syncToRoll() }
            Button("Lock Colour Balance for Selection") { app.lockBalanceToSelection() }.keyboardShortcut("l", modifiers: [.command, .shift])
            Button("Unlock Colour Balance") { app.unlockBalance() }
            Button("Reset Frame") { app.resetCurrent() }.keyboardShortcut("r", modifiers: [.command, .shift])
            Divider()
            Button("Previous Frame  (← or ⇧Tab)") { app.step(-1) }
            Button("Next Frame  (→ or Tab)") { app.step(1) }
        }
    }
}
