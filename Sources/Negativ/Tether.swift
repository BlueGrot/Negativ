import Foundation
import ImageCaptureCore

/// Shooting from a Sony camera on USB (in PC Remote mode) straight into a roll.
///
/// macOS's Image Capture opens the camera and passes raw PTP commands through to it; the shutter
/// and the file transfer are Sony's own extension (the "SDIO" commands, protocol version 300), as
/// used by Imaging Edge and libgphoto2:
/// 1. SDIO connect 1 and 2, read the extension's property list, connect 3, and give the
///    application priority over the camera's own controls (0xD25A = 1).
/// 2. The camera needs a few seconds after that before it will shoot.
/// 3. Shutter: half press (0xD2C1 = 2), full press (0xD2C2 = 2), release both (= 1).
/// 4. When "object in memory" (0xD215) reaches 0x8000 and up, the file waits at handle 0xFFFFC001;
///    each GetObject hands over one (RAW, then JPEG when shooting both).
final class SonyTether: NSObject, ObservableObject {
    enum Status: Equatable {
        case none
        case connecting(String)
        case ready(String)
        case busy(String)
        case failed(String, String)
    }

    struct Shot {
        let name: String
        let data: Data
    }

    struct PTPError: LocalizedError {
        let message: String
        var errorDescription: String? { message }
    }

    @Published private(set) var status: Status = .none

    var cameraName: String? {
        switch status {
        case .none: return nil
        case .connecting(let n), .ready(let n), .busy(let n), .failed(let n, _): return n
        }
    }
    var isReady: Bool { if case .ready = status { return true } else { return false } }

    private let browser = ICDeviceBrowser()
    private var camera: ICCameraDevice?
    /// The camera ignores the shutter for a few seconds after the connection is set up.
    private var readyAt = Date.distantFuture

    private static let sony = 0x054c

    // Sony extension operations and properties.
    private enum Op {
        static let connect: UInt16 = 0x9201
        static let extInfo: UInt16 = 0x9202
        static let setValueA: UInt16 = 0x9205
        static let control: UInt16 = 0x9207
        static let allProps: UInt16 = 0x9209
        static let objectInfo: UInt16 = 0x1008
        static let object: UInt16 = 0x1009
    }
    private enum Prop {
        static let focusMode: UInt16 = 0x500A
        static let focusFound: UInt16 = 0xD213
        static let inMemory: UInt16 = 0xD215
        static let priority: UInt16 = 0xD25A
        static let halfPress: UInt16 = 0xD2C1
        static let fullPress: UInt16 = 0xD2C2
        static let magnifier: UInt16 = 0xD254
    }
    private static let inRAM: UInt32 = 0xFFFF_C001
    private static let liveView: UInt32 = 0xFFFF_C002

    override init() {
        super.init()
        browser.delegate = self
        browser.browsedDeviceTypeMask = ICDeviceTypeMask(rawValue:
            ICDeviceTypeMask.camera.rawValue | ICDeviceLocationTypeMask.local.rawValue)!
        browser.start()
    }

    // MARK: Capture

    /// Takes one picture and returns its file(s) as the camera named them.
    func capture() async throws -> [Shot] {
        guard camera != nil, case .ready(let name) = status else { throw PTPError(message: "No camera ready") }
        await MainActor.run { status = .busy(name) }
        defer { DispatchQueue.main.async { if case .busy(let n) = self.status { self.status = .ready(n) } } }

        let wait = readyAt.timeIntervalSinceNow
        if wait > 0 { try await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }

        // A file left in the camera's memory by an earlier, interrupted transfer would be taken
        // for this shot: clear it first.
        for _ in 0..<4 {
            guard try await props()[Prop.inMemory].map({ $0 > 0x8000 }) == true else { break }
            _ = try await send(Op.object, [Self.inRAM])
        }

        try await control(Prop.halfPress, 2)
        try await control(Prop.fullPress, 2)
        // Hold the button while autofocus looks for focus (at most a second; not in manual focus).
        if try await props()[Prop.focusMode] != 1 {
            let until = Date().addingTimeInterval(1)
            while Date() < until {
                if let f = try await props()[Prop.focusFound], f == 2 || f == 3 { break }
                try await Task.sleep(nanoseconds: 50_000_000)
            }
        }
        try await control(Prop.fullPress, 1)
        try await control(Prop.halfPress, 1)

        // 30 s is the longest shutter time, plus time to write the file.
        let deadline = Date().addingTimeInterval(35)
        while try await (props()[Prop.inMemory] ?? 0) < 0x8000 {
            if Date() > deadline { throw PTPError(message: "The camera took the picture but didn't send it") }
            try await Task.sleep(nanoseconds: 100_000_000)
        }
        var shots: [Shot] = []
        repeat {
            let info = try await send(Op.objectInfo, [Self.inRAM])
            let data = try await send(Op.object, [Self.inRAM])
            guard !data.isEmpty else { break }
            shots.append(Shot(name: Self.fileName(info) ?? "capture.arw", data: data))
            // RAW+JPEG: the second file follows the first.
            try await Task.sleep(nanoseconds: 150_000_000)
        } while try await (props()[Prop.inMemory] ?? 0) > 0x8000 && shots.count < 4
        guard !shots.isEmpty else { throw PTPError(message: "The camera didn't send the picture") }
        return shots
    }

    // MARK: Live view

    /// The camera's current live view picture (JPEG), or nil when none is ready yet.
    /// Sony keeps it at object 0xFFFFC002: a header whose first word is the offset of the JPEG.
    func liveViewJPEG() async throws -> Data? {
        guard camera != nil, isReady else { return nil }
        let blob: Data
        do {
            blob = try await send(Op.object, [Self.liveView])
        } catch {
            return nil // busy (shooting) or not ready yet: try again on the next frame
        }
        let b = [UInt8](blob)
        guard b.count > 8 else { return nil }
        let offset = Int(b[0]) | Int(b[1]) << 8 | Int(b[2]) << 16 | Int(b[3]) << 24
        if offset + 1 < b.count, b[offset] == 0xFF, b[offset + 1] == 0xD8 { return blob.subdata(in: blob.startIndex + offset..<blob.endIndex) }
        // Fall back to the first JPEG start marker.
        guard let i = (0..<(b.count - 1)).first(where: { b[$0] == 0xFF && b[$0 + 1] == 0xD8 }) else { return nil }
        return blob.subdata(in: blob.startIndex + i..<blob.endIndex)
    }

    /// Magnifies the live view `ratio` tenths around `point` (normalised, origin top-left).
    /// (The camera refuses it as busy for its first seconds after connecting.)
    func setMagnifier(_ ratio: Int, at point: CGPoint) async {
        let wait = readyAt.timeIntervalSinceNow
        if wait > 0 { try? await Task.sleep(nanoseconds: UInt64(wait * 1e9)) }
        // The camera's magnifier position is in a 640 × 480 grid.
        let x = UInt64(max(0, min(639, (point.x * 640).rounded())))
        let y = UInt64(max(0, min(479, (point.y * 480).rounded())))
        let value = UInt64(ratio) << 32 | x << 16 | y
        do {
            _ = try await send(Op.setValueA, [UInt32(Prop.magnifier)], out: withUnsafeBytes(of: value.littleEndian) { Data($0) })
        } catch { NSLog("magnifier: %@", error.localizedDescription) }
    }

    // MARK: Session

    private func connect(_ cam: ICCameraDevice) {
        Task {
            do {
                _ = try await send(Op.connect, [1, 0, 0])
                _ = try await send(Op.connect, [2, 0, 0])
                _ = try await send(Op.extInfo, [300])
                _ = try await send(Op.connect, [3, 0, 0])
                _ = try await send(Op.setValueA, [UInt32(Prop.priority)], out: Data([1]))
                readyAt = Date().addingTimeInterval(3)
                await MainActor.run { status = .ready(cam.name ?? "Camera") }
            } catch {
                await MainActor.run {
                    status = .failed(cam.name ?? "Camera", "No remote control. Set the camera's USB connection to PC Remote.")
                }
            }
        }
    }

    // MARK: PTP

    private func control(_ prop: UInt16, _ value: UInt16) async throws {
        _ = try await send(Op.control, [UInt32(prop)], out: withUnsafeBytes(of: value.littleEndian) { Data($0) })
    }

    /// Sends one PTP operation; returns the data phase. Throws unless the camera answers OK.
    private func send(_ code: UInt16, _ params: [UInt32] = [], out: Data? = nil) async throws -> Data {
        guard let cam = camera else { throw PTPError(message: "Camera disconnected") }
        var cmd = Data()
        func u32(_ v: UInt32) { withUnsafeBytes(of: v.littleEndian) { cmd.append(contentsOf: $0) } }
        func u16(_ v: UInt16) { withUnsafeBytes(of: v.littleEndian) { cmd.append(contentsOf: $0) } }
        u32(UInt32(12 + 4 * params.count)); u16(1); u16(code); u32(0); params.forEach(u32)
        return try await withCheckedThrowingContinuation { cont in
            cam.requestSendPTPCommand(cmd, outData: out) { data, response, error in
                if let error { cont.resume(throwing: error); return }
                let rc: UInt16 = response.count >= 8 ? UInt16(response[response.startIndex + 6]) | UInt16(response[response.startIndex + 7]) << 8 : 0
                if rc == 0x2001 {
                    cont.resume(returning: data)
                } else {
                    cont.resume(throwing: PTPError(message: String(format: "Camera refused operation %04X (response %04X)", code, rc)))
                }
            }
        }
    }

    /// Current values of the camera's numeric properties.
    private func props() async throws -> [UInt16: Int64] {
        Self.parseProps(try await send(Op.allProps))
    }

    /// Sony's property list: a count, then per property its code, type, get/set, enabled, default
    /// and current value, and a form (range, or two enumerations in protocol 300).
    static func parseProps(_ d: Data) -> [UInt16: Int64] {
        let b = [UInt8](d)
        var out: [UInt16: Int64] = [:]
        func u(_ o: Int, _ n: Int) -> UInt64? {
            guard o + n <= b.count else { return nil }
            var v: UInt64 = 0
            for i in 0..<n { v |= UInt64(b[o + i]) << (8 * i) }
            return v
        }
        let sizes: [UInt16: Int] = [1: 1, 2: 1, 3: 2, 4: 2, 5: 4, 6: 4, 7: 8, 8: 8]
        func skip(_ o: Int, _ t: UInt16) -> Int? {
            if t == 0xFFFF { return o < b.count ? o + 1 + 2 * Int(b[o]) : nil }
            if t & 0x4000 != 0, let n = u(o, 4), let s = sizes[t & 0xFF] { return o + 4 + Int(n) * s }
            return sizes[t].map { o + $0 }
        }
        guard let count = u(0, 8) else { return out }
        var o = 8
        for _ in 0..<count {
            guard let code = u(o, 2), let t16 = u(o + 2, 2) else { break }
            let t = UInt16(t16)
            o += 6
            guard let cur = skip(o, t), let next = skip(cur, t) else { break }
            if let s = sizes[t], let v = u(cur, s) {
                // Signed types are the odd ones.
                let signed = t % 2 == 1
                out[UInt16(code)] = signed ? Int64(truncatingIfNeeded: v << (64 - 8 * s)) >> (64 - 8 * s) : Int64(v)
            }
            o = next
            guard o < b.count else { break }
            let form = b[o]; o += 1
            if form == 1 {
                for _ in 0..<3 { guard let n = skip(o, t) else { return out }; o = n }
            } else if form == 2 {
                for _ in 0..<2 {
                    guard let k = u(o, 2) else { return out }
                    o += 2
                    for _ in 0..<k { guard let n = skip(o, t) else { return out }; o = n }
                }
            }
        }
        return out
    }

    /// File name from a PTP ObjectInfo dataset.
    static func fileName(_ d: Data) -> String? {
        let b = [UInt8](d)
        let o = 52
        guard b.count > o else { return nil }
        let n = Int(b[o])
        guard n > 1, b.count >= o + 1 + 2 * n else { return nil }
        let units = (0..<(n - 1)).map { UInt16(b[o + 1 + 2 * $0]) | UInt16(b[o + 2 + 2 * $0]) << 8 }
        let name = String(decoding: units, as: UTF16.self)
        return name.isEmpty ? nil : name
    }
}

extension SonyTether: ICDeviceBrowserDelegate, ICCameraDeviceDelegate {
    func deviceBrowser(_ browser: ICDeviceBrowser, didAdd device: ICDevice, moreComing: Bool) {
        guard device.usbVendorID == Self.sony, camera == nil, let cam = device as? ICCameraDevice else { return }
        camera = cam
        cam.delegate = self
        DispatchQueue.main.async { self.status = .connecting(cam.name ?? "Camera") }
        cam.requestOpenSession()
    }

    func deviceBrowser(_ browser: ICDeviceBrowser, didRemove device: ICDevice, moreGoing: Bool) {
        guard device == camera else { return }
        camera = nil
        DispatchQueue.main.async { self.status = .none }
    }

    func device(_ device: ICDevice, didOpenSessionWithError error: (any Error)?) {
        if let error, let cam = device as? ICCameraDevice {
            DispatchQueue.main.async { self.status = .failed(cam.name ?? "Camera", error.localizedDescription) }
        }
    }

    func deviceDidBecomeReady(_ device: ICDevice) {
        guard let cam = device as? ICCameraDevice, cam == camera else { return }
        connect(cam)
    }

    func device(_ device: ICDevice, didCloseSessionWithError error: (any Error)?) {}
    func didRemove(_ device: ICDevice) {
        guard device == camera else { return }
        camera = nil
        DispatchQueue.main.async { self.status = .none }
    }
    func cameraDevice(_ camera: ICCameraDevice, didAdd items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didRemove items: [ICCameraItem]) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveThumbnail thumbnail: CGImage?, for item: ICCameraItem, error: (any Error)?) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceiveMetadata metadata: [AnyHashable: Any]?, for item: ICCameraItem, error: (any Error)?) {}
    func cameraDevice(_ camera: ICCameraDevice, didRenameItems items: [ICCameraItem]) {}
    func cameraDeviceDidChangeCapability(_ camera: ICCameraDevice) {}
    func cameraDevice(_ camera: ICCameraDevice, didReceivePTPEvent eventData: Data) {}
    func deviceDidBecomeReady(withCompleteContentCatalog device: ICCameraDevice) {}
    func cameraDeviceDidRemoveAccessRestriction(_ device: ICDevice) {}
    func cameraDeviceDidEnableAccessRestriction(_ device: ICDevice) {}
}
