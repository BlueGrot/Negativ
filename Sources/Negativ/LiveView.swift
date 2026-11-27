import SwiftUI
import AppKit
import ImageIO

/// The tethered camera's live view, for framing and focusing a scan: focus peaking marks what is
/// sharp, the camera's magnifier enlarges a spot to the film grain, and a focus figure (detail in
/// the picture) rises as the grain comes into focus.
final class LiveViewModel: ObservableObject {
    enum Peaking: String, CaseIterable, Identifiable {
        case off, low, mid, high
        var id: String { rawValue }
        var label: String {
            switch self {
            case .off: return "Off"
            case .low: return "Low"
            case .mid: return "Mid"
            case .high: return "High"
            }
        }
        /// Gradient (0–255 luma per pixel step) a pixel needs to be marked.
        var threshold: Float {
            switch self {
            case .off: return .infinity
            case .low: return 70
            case .mid: return 48
            case .high: return 32
            }
        }
    }

    /// Magnifications the A7C offers, in tenths.
    static let ratios = [0, 59, 117]

    @Published var isOn = false {
        didSet { if isOn != oldValue { isOn ? start() : stop() } }
    }
    @Published private(set) var image: CGImage?
    @Published var peaking: Peaking = Peaking(rawValue: UserDefaults.standard.string(forKey: "peaking") ?? "") ?? .mid {
        didSet { UserDefaults.standard.set(peaking.rawValue, forKey: "peaking") }
    }
    /// Magnification in tenths (0 = whole frame).
    @Published private(set) var ratio = 0
    /// Centre of the magnified area (normalised, of the whole frame).
    @Published private(set) var centre = CGPoint(x: 0.5, y: 0.5)
    /// How much fine detail the picture holds (mean squared gradient); rises with focus.
    @Published private(set) var focus: Double = 0
    /// Highest focus figure since the view or the magnification last changed.
    @Published private(set) var bestFocus: Double = 0

    let tether: SonyTether
    private var task: Task<Void, Never>?

    init(tether: SonyTether) {
        self.tether = tether
    }

    private func start() {
        task?.cancel()
        bestFocus = 0
        task = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                guard let jpeg = try? await self.tether.liveViewJPEG() else {
                    try? await Task.sleep(nanoseconds: 60_000_000)
                    continue
                }
                let level = self.peaking
                guard let frame = await Task.detached(priority: .userInitiated, operation: {
                    Self.process(jpeg, peaking: level)
                }).value else { continue }
                await MainActor.run {
                    guard self.isOn else { return }
                    self.image = frame.image
                    self.focus = frame.focus
                    self.bestFocus = max(self.bestFocus, frame.focus)
                }
            }
        }
    }

    private func stop() {
        task?.cancel()
        task = nil
        image = nil
        if ratio != 0 { setRatio(0) }
    }

    /// Magnifies (or not) around `point`, normalised in the whole frame.
    func setRatio(_ r: Int, at point: CGPoint? = nil) {
        let p = point ?? centre
        ratio = r
        centre = CGPoint(x: min(max(p.x, 0), 1), y: min(max(p.y, 0), 1))
        bestFocus = 0
        let tether = self.tether, c = centre
        Task { await tether.setMagnifier(r, at: c) }
    }

    /// A click in the live view at `p` (normalised in the view): magnifies there, or, when
    /// magnified already, moves the magnified area to it.
    func clicked(at p: CGPoint) {
        if ratio == 0 {
            setRatio(Self.ratios[1], at: p)
        } else {
            let span = 10 / Double(ratio)
            setRatio(ratio, at: CGPoint(x: centre.x + (p.x - 0.5) * span, y: centre.y + (p.y - 0.5) * span))
        }
    }

    func stepRatio() {
        let i = Self.ratios.firstIndex(of: ratio) ?? 0
        setRatio(Self.ratios[(i + 1) % Self.ratios.count])
    }

    func resetBest() { bestFocus = focus }

    /// Shooting cancels the camera's magnifier.
    func didCapture() {
        if ratio != 0 { ratio = 0; bestFocus = 0 }
    }

    // MARK: Processing

    struct Frame {
        let image: CGImage
        let focus: Double
    }

    /// Decodes a live view JPEG, marks the sharp edges in red and measures the detail.
    static func process(_ jpeg: Data, peaking: Peaking) -> Frame? {
        guard let src = CGImageSourceCreateWithData(jpeg as CFData, nil),
              let cg = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let w = cg.width, h = cg.height
        guard w > 2, h > 2,
              let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8, bytesPerRow: w * 4,
                                  space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                  bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        ctx.draw(cg, in: CGRect(x: 0, y: 0, width: w, height: h))
        guard let base = ctx.data else { return nil }
        let px = base.bindMemory(to: UInt8.self, capacity: w * h * 4)

        var luma = [Float](repeating: 0, count: w * h)
        for i in 0..<(w * h) {
            luma[i] = 0.2126 * Float(px[i * 4]) + 0.7152 * Float(px[i * 4 + 1]) + 0.0722 * Float(px[i * 4 + 2])
        }
        let t2 = peaking.threshold * peaking.threshold
        var sum: Double = 0
        var marks: [Int] = []
        for y in 1..<(h - 1) {
            for x in 1..<(w - 1) {
                let i = y * w + x
                let gx = luma[i + 1] - luma[i - 1], gy = luma[i + w] - luma[i - w]
                let g2 = gx * gx + gy * gy
                sum += Double(g2)
                if g2 > t2 { marks.append(i) }
            }
        }
        for i in marks {
            px[i * 4] = 255; px[i * 4 + 1] = 40; px[i * 4 + 2] = 40
        }
        guard let out = ctx.makeImage() else { return nil }
        return Frame(image: out, focus: sum / Double((w - 2) * (h - 2)))
    }
}

struct LiveViewCanvas: View {
    @EnvironmentObject var app: AppModel
    @ObservedObject var live: LiveViewModel

    var body: some View {
        VStack(spacing: 0) {
            GeometryReader { geo in
                ZStack {
                    Color(white: 0.09)
                    if let img = live.image {
                        let box = CGRect(origin: .zero, size: geo.size).insetBy(dx: 16, dy: 16)
                        let fit = fitRect(aspect: Double(img.width) / Double(img.height), in: box)
                        Image(decorative: img, scale: 1)
                            .resizable()
                            .interpolation(.medium)
                            .frame(width: fit.width, height: fit.height)
                            .position(x: fit.midX, y: fit.midY)
                            .onTapGesture(coordinateSpace: .local) { p in
                                live.clicked(at: CGPoint(x: (p.x - fit.minX) / fit.width, y: (p.y - fit.minY) / fit.height))
                            }
                            .help(live.ratio == 0 ? "Click to magnify there" : "Click to move the magnified area")
                    } else {
                        VStack(spacing: 8) {
                            ProgressView()
                            Text(app.tether.isReady ? "Waiting for the camera's live view…" : "No camera").foregroundStyle(.secondary)
                        }
                    }
                }
            }
            Divider()
            controls
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .background(Color(white: 0.11))
        }
    }

    private var controls: some View {
        HStack(spacing: 18) {
            HStack(spacing: 6) {
                Text("Magnify").fixedSize().foregroundStyle(.secondary)
                Picker("Magnify", selection: Binding(get: { live.ratio }, set: { live.setRatio($0) })) {
                    ForEach(LiveViewModel.ratios, id: \.self) { r in
                        Text(r == 0 ? "Off" : String(format: "%.1f×", Double(r) / 10)).tag(r)
                    }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                .help("Camera magnifier (M). Click in the picture to magnify or move")
            }
            HStack(spacing: 6) {
                Text("Peaking").foregroundStyle(.secondary).fixedSize()
                Picker("Peaking", selection: $live.peaking) {
                    ForEach(LiveViewModel.Peaking.allCases) { Text($0.label).tag($0) }
                }
                .labelsHidden()
                .pickerStyle(.segmented)
                .fixedSize()
                .help("Focus peaking (P): marks sharp edges in red")
            }
            FocusMeter(focus: live.focus, best: live.bestFocus)
                .onTapGesture { live.resetBest() }
                .help("Detail in the picture: rises as the grain comes into focus. The mark is the best since magnifying; click to reset it")
            Spacer()
            Button { app.captureFromCamera() } label: {
                Label("Take Picture", systemImage: "camera.shutter.button")
            }
            .disabled(!app.tether.isReady || app.capturing)
            .help("Take a picture (Space)")
        }
        .controlSize(.small)
    }

    private func fitRect(aspect: Double, in box: CGRect) -> CGRect {
        var w = box.width, h = w / aspect
        if h > box.height { h = box.height; w = h * aspect }
        return CGRect(x: box.midX - w / 2, y: box.midY - h / 2, width: w, height: h)
    }
}

/// Focus figure on a log scale, with a mark at the best seen.
struct FocusMeter: View {
    let focus: Double
    let best: Double

    private func level(_ v: Double) -> Double {
        // Roughly 10 (blurred) to 10 000 (crisp edges everywhere) on a log scale.
        min(1, max(0, (log10(max(v, 1)) - 1) / 3))
    }

    var body: some View {
        HStack(spacing: 6) {
            Text("Focus").foregroundStyle(.secondary).fixedSize()
            GeometryReader { g in
                ZStack(alignment: .leading) {
                    RoundedRectangle(cornerRadius: 2).fill(Color(white: 0.2))
                    RoundedRectangle(cornerRadius: 2).fill(Color.accentColor)
                        .frame(width: g.size.width * level(focus))
                    if best > 0 {
                        Rectangle().fill(Color.white)
                            .frame(width: 2)
                            .offset(x: g.size.width * level(best) - 1)
                    }
                }
            }
            .frame(width: 140, height: 8)
            Text(String(format: "%.0f", focus)).monospacedDigit().foregroundStyle(.secondary)
                .frame(width: 44, alignment: .trailing)
        }
    }
}
