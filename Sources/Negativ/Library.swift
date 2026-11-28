import Foundation
import AppKit
import UniformTypeIdentifiers
import Combine

/// One editable frame: a scan file, or a virtual copy of it (for scans holding several frames).
struct FrameRef: Hashable, Identifiable {
    let url: URL
    /// 0 is the scan itself; 1, 2… are virtual copies sharing the file.
    let copy: Int

    init(url: URL, copy: Int = 0) {
        self.url = url
        self.copy = copy
    }

    var id: String { key }
    /// Sidecar key: the file name, plus "#n" for copies.
    var key: String { copy == 0 ? url.lastPathComponent : "\(url.lastPathComponent)#\(copy + 1)" }
    var stem: String { url.deletingPathExtension().lastPathComponent }
    var displayName: String { copy == 0 ? stem : "\(stem) (\(copy + 1))" }
    var exportStem: String { copy == 0 ? stem : "\(stem)-\(copy + 1)" }
}

/// One folder of scans plus its edit sidecar (`.negativ.json`).
final class RollStore: ObservableObject {
    let folder: URL
    @Published private(set) var files: [URL] = []
    @Published private(set) var frames: [FrameRef] = []
    @Published private(set) var settings: [String: EditSettings] = [:]
    /// Called on the main queue when a frame's default settings were filled in by film-type
    /// detection; the second value is what detection had set before (nil: nothing).
    var onDefaultsDetected: ((FrameRef, EditSettings, EditSettings?) -> Void)?
    private var saveWork: DispatchWorkItem?
    private var detecting = false { didSet { isReadingEdges = detecting } }
    @Published private(set) var isReadingEdges = false
    /// What auto crop found against the perforations, per frame (kept while the roll is open).
    var perforationFindings: [String: AutoCrop.Result] = [:]
    /// Where this roll's frames start against the perforations, once frames with clear gaps agree.
    var perforationOffset: Double? { AutoCrop.rollOffset(Array(perforationFindings.values)) }

    /// What the film edge says, per scan file (name), once read. Kept in `.negativ-edge.json`.
    @Published private(set) var edges: [String: EdgeReader.Reading] = [:]

    var name: String { folder.lastPathComponent }
    private var sidecar: URL { folder.appendingPathComponent(".negativ.json") }
    private var edgeFile: URL { folder.appendingPathComponent(".negativ-edge.json") }

    init(folder: URL) {
        self.folder = folder
        if let data = try? Data(contentsOf: sidecar),
           let s = try? JSONDecoder().decode([String: EditSettings].self, from: data) {
            settings = s
        }
        if let data = try? Data(contentsOf: edgeFile),
           let e = try? JSONDecoder().decode([String: EdgeReader.Reading].self, from: data) {
            edges = e
        }
        reload()
    }

    func reload() {
        let list = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])) ?? []
        files = list.filter(Pipeline.isSupported)
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        rebuildFrames()
    }

    private func rebuildFrames() {
        frames = files.flatMap { url -> [FrameRef] in
            let name = url.lastPathComponent
            let copies = settings.keys.compactMap { k -> Int? in
                guard k.hasPrefix(name + "#"), let n = Int(k.dropFirst(name.count + 1)), n >= 2 else { return nil }
                return n - 1
            }
            return [FrameRef(url: url)] + copies.sorted().map { FrameRef(url: url, copy: $0) }
        }
    }

    func hasSettings(_ f: FrameRef) -> Bool { settings[f.key] != nil }

    func settings(for f: FrameRef) -> EditSettings {
        settings[f.key] ?? EditSettings()
    }

    func set(_ s: EditSettings, for f: FrameRef) {
        settings[f.key] = s
        scheduleSave()
    }

    /// Adds a virtual copy of `f` with the given settings and returns it.
    @discardableResult
    func addCopy(of f: FrameRef, settings s: EditSettings) -> FrameRef {
        let n = (frames.filter { $0.url == f.url }.map(\.copy).max() ?? 0) + 1
        let copy = FrameRef(url: f.url, copy: n)
        settings[copy.key] = s
        rebuildFrames()
        scheduleSave()
        return copy
    }

    func removeCopy(_ f: FrameRef) {
        guard f.copy > 0 else { return }
        settings[f.key] = nil
        rebuildFrames()
        scheduleSave()
    }

    func edge(for f: FrameRef) -> EdgeReader.Reading? { edges[f.url.lastPathComponent] }

    /// The stock the film edge names for this frame: its own edge, else the nearest scan in the
    /// folder whose edge names one (scans of one strip lie next to each other, and a strip's
    /// stock is printed only every few frames).
    /// `colourNegative`: only stocks of that kind (when the scan's own film says which).
    func edgeStock(near f: FrameRef, reach: Int = 6, colourNegative: Bool? = nil) -> EdgeReader.Stock? {
        if let own = edges[f.url.lastPathComponent]?.stock { return own }
        guard let i = files.firstIndex(of: f.url) else { return nil }
        for d in 1...reach {
            for j in [i - d, i + d] where files.indices.contains(j) {
                if let st = edges[files[j].lastPathComponent]?.stock,
                   colourNegative == nil || colourNegative == (st.mode == .colorNegative) { return st }
            }
        }
        return nil
    }

    /// Whether the nearest scan whose edge text could be read reads mirrored (a strip lies the
    /// same way up from frame to frame, though its text is printed only every few frames).
    /// Only scans of the same stock count (`stock`: its label).
    func edgeMirrored(near f: FrameRef, stock: String, reach: Int = 3) -> Bool? {
        guard let i = files.firstIndex(of: f.url) else { return nil }
        for d in 0...reach {
            for j in d == 0 ? [i] : [i - d, i + d] where files.indices.contains(j) {
                guard let e = edges[files[j].lastPathComponent], e.stock?.label == stock || (d == 0 && e.stock == nil)
                else { continue }
                if let m = e.mirrored { return m }
            }
        }
        return nil
    }

    /// Default settings for a frame from its film edge: the stock's kind of film (and profile),
    /// flipped when the strip reads mirrored. nil when no edge nearby says what the film is.
    /// `colourNegative`: whether the scan's film has a colour negative's orange mask; a
    /// neighbour's stock is only taken when it agrees (a folder may hold strips of different films).
    func edgeDefaults(for f: FrameRef, colourNegative: Bool? = nil) -> EditSettings? {
        guard let st = edgeStock(near: f, colourNegative: colourNegative) else { return nil }
        var s = EditSettings(mode: st.mode)
        if st.mode == .colorNegative, let film = st.film { s.film = film }
        if edgeMirrored(near: f, stock: st.label) == true { s.flipH = true }
        return s
    }

    /// Reads the film edge of every scan not read yet, and fills in default settings (kind of
    /// film, stock, mirroring) for scans that have never been edited: from the edge where it says
    /// what the film is, else B&W mode for scans that look monochrome. In the background, in roll order.
    func detectDefaults(queue: OperationQueue) {
        guard !detecting else { return }
        detecting = true
        let refs = files.map { FrameRef(url: $0) }
        let fresh = Set(refs.filter { !hasSettings($0) })
        var auto: [FrameRef: EditSettings] = [:]          // what detection set, to revise at the end
        var looks: [FrameRef: Bool] = [:]                 // fresh scans: orange-masked film or not
        let group = DispatchGroup()
        for f in refs where edges[f.url.lastPathComponent] == nil || fresh.contains(f) {
            group.enter()
            queue.addOperation {
                defer { group.leave() }
                let known = DispatchQueue.main.sync { self.edges[f.url.lastPathComponent] }
                let reading = known ?? EdgeReader.read(f.url)
                let orange = fresh.contains(f) ? EdgeReader.filmOrange(f.url) : nil
                let mono = fresh.contains(f)
                    ? Pipeline.loadPreview(f.url, settings: EditSettings(), maxDim: 600).map(Processor.looksMonochrome) ?? false
                    : false
                DispatchQueue.main.async {
                    if let orange { looks[f] = orange >= 2 }
                    if known == nil, let reading { self.edges[f.url.lastPathComponent] = reading; self.scheduleSave() }
                    guard fresh.contains(f), !self.hasSettings(f) else { return }
                    var s: EditSettings? = reading?.stock != nil ? self.edgeDefaults(for: f) : nil
                    if s == nil, mono { s = EditSettings(mode: .bwNegative) }
                    guard let s else { return }
                    self.set(s, for: f); auto[f] = s
                    self.onDefaultsDetected?(f, s, nil)
                }
            }
        }
        group.notify(queue: .main) {
            // Scans whose own edge said nothing take the stock of their neighbours on the strip
            for f in fresh {
                guard self.settings[f.key] == nil || self.settings[f.key] == auto[f],
                      let s = self.edgeDefaults(for: f, colourNegative: looks[f]), s != self.settings(for: f) else { continue }
                let before = auto[f]
                self.set(s, for: f)
                self.onDefaultsDetected?(f, s, before)
            }
            self.detecting = false
        }
    }

    private func scheduleSave() {
        saveWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.save() }
        saveWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    func save() {
        let enc = JSONEncoder()
        enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        if let data = try? enc.encode(settings) { try? data.write(to: sidecar, options: .atomic) }
        if !edges.isEmpty, let data = try? enc.encode(edges) { try? data.write(to: edgeFile, options: .atomic) }
    }
}

struct CardRef: Identifiable, Hashable {
    let url: URL
    var id: URL { url }
    var name: String { url.lastPathComponent }
}

final class AppModel: ObservableObject {
    static let shared = AppModel()

    @Published var libraryRoot: URL
    @Published private(set) var rolls: [URL] = []
    @Published private(set) var cards: [CardRef] = []
    @Published var selectedRoll: URL? {
        didSet { if selectedRoll != oldValue { openRoll() } }
    }
    @Published private(set) var roll: RollStore?
    @Published var current: FrameRef? {
        didSet { if current != oldValue { openCurrent() } }
    }
    @Published var selection: Set<FrameRef> = []
    @Published var importSource: CardRef?
    @Published var showExport = false
    @Published var clipboard: EditSettings?

    @Published private(set) var autoCropping = 0
    @Published private(set) var splitting = 0
    @Published private(set) var capturing = false
    /// Auto crop each picture taken from the camera as it arrives.
    @Published var autoCropCaptures = UserDefaults.standard.object(forKey: "autoCropCaptures") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoCropCaptures, forKey: "autoCropCaptures") }
    }

    let tether = SonyTether()
    private(set) lazy var live = LiveViewModel(tether: tether)

    let editor = EditorModel()
    private var observers: [Any] = []
    private let background: OperationQueue = {
        let q = OperationQueue()
        q.maxConcurrentOperationCount = 3
        q.qualityOfService = .userInitiated
        return q
    }()

    private static let rootKey = "libraryRoot"
    private static let extraKey = "extraRolls"

    init() {
        if let p = UserDefaults.standard.string(forKey: Self.rootKey) {
            libraryRoot = URL(fileURLWithPath: p)
        } else {
            libraryRoot = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0].appendingPathComponent("Negativ")
        }
        try? FileManager.default.createDirectory(at: libraryRoot, withIntermediateDirectories: true)
        editor.onChange = { [weak self] frame, s in self?.roll?.set(s, for: frame) }
        refreshRolls()
        refreshCards()
        selectedRoll = rolls.first

        let nc = NSWorkspace.shared.notificationCenter
        observers.append(nc.addObserver(forName: NSWorkspace.didMountNotification, object: nil, queue: .main) { [weak self] note in
            guard let self else { return }
            self.refreshCards()
            // A freshly inserted card opens the import sheet straight away.
            if let vol = note.userInfo?[NSWorkspace.volumeURLUserInfoKey] as? URL,
               let card = self.cards.first(where: { $0.url.standardizedFileURL == vol.standardizedFileURL }),
               self.importSource == nil, !self.showExport {
                self.importSource = card
            }
        })
        observers.append(nc.addObserver(forName: NSWorkspace.didUnmountNotification, object: nil, queue: .main) { [weak self] _ in
            self?.refreshCards()
        })
        installKeyMonitor()
    }

    // MARK: Library

    var extraRolls: [URL] {
        (UserDefaults.standard.stringArray(forKey: Self.extraKey) ?? []).map { URL(fileURLWithPath: $0) }
    }

    func refreshRolls() {
        let subs = (try? FileManager.default.contentsOfDirectory(at: libraryRoot, includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])) ?? []
        let dirs = subs.filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedDescending }
        rolls = (dirs + extraRolls.filter { FileManager.default.fileExists(atPath: $0.path) && !dirs.contains($0) })
            .map(\.standardizedFileURL)
    }

    func refreshCards() {
        let vols = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: nil, options: [.skipHiddenVolumes]) ?? []
        cards = vols.filter { FileManager.default.fileExists(atPath: $0.appendingPathComponent("DCIM").path) }.map(CardRef.init)
    }

    func chooseLibraryRoot() {
        guard let url = pickFolder(prompt: "Use as Library") else { return }
        libraryRoot = url
        UserDefaults.standard.set(url.path, forKey: Self.rootKey)
        refreshRolls()
        selectedRoll = rolls.first
    }

    /// Open… : image files or folders.
    func openFiles() {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = true
        p.allowsMultipleSelection = true
        p.allowedContentTypes = [.image, .rawImage, .folder]
        p.prompt = "Open"
        if p.runModal() == .OK { open(p.urls) }
    }

    /// Opens files or folders (from Open…, drag and drop, Finder or the Dock). A folder becomes a
    /// roll; a file opens in its folder's roll with that frame selected.
    func open(_ urls: [URL]) {
        var folder: URL?
        var files: [URL] = []
        for url in urls {
            let isDir = (try? url.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true
            if isDir {
                folder = url
            } else if Pipeline.isSupported(url) {
                files.append(url)
                folder = folder ?? url.deletingLastPathComponent()
            }
        }
        guard let folder else { return }
        addRoll(folder)
        selectedRoll = folder.standardizedFileURL
        guard let roll, !files.isEmpty else { return }
        let wanted = Set(files.map { $0.standardizedFileURL.path })
        let frames = roll.frames.filter { wanted.contains($0.url.standardizedFileURL.path) }
        if let first = frames.first {
            current = first
            selection = Set(frames)
        }
    }

    /// Lists a folder as a roll (library subfolders already are).
    private func addRoll(_ url: URL) {
        let dir = url.standardizedFileURL
        guard dir.deletingLastPathComponent() != libraryRoot.standardizedFileURL else { refreshRolls(); return }
        var extra = UserDefaults.standard.stringArray(forKey: Self.extraKey) ?? []
        if !extra.contains(dir.path) { extra.append(dir.path) }
        UserDefaults.standard.set(extra, forKey: Self.extraKey)
        refreshRolls()
    }

    func removeFromList(_ url: URL) {
        var extra = UserDefaults.standard.stringArray(forKey: Self.extraKey) ?? []
        extra.removeAll { $0 == url.path }
        UserDefaults.standard.set(extra, forKey: Self.extraKey)
        refreshRolls()
        if selectedRoll == url { selectedRoll = rolls.first }
    }

    func importFromFolder() {
        guard let url = pickFolder(prompt: "Import") else { return }
        importSource = CardRef(url: url)
    }

    func pickFolder(prompt: String) -> URL? {
        let p = NSOpenPanel()
        p.canChooseDirectories = true
        p.canChooseFiles = false
        p.allowsMultipleSelection = false
        p.prompt = prompt
        return p.runModal() == .OK ? p.url : nil
    }

    private func openRoll() {
        roll?.save()
        guard let selectedRoll else {
            roll = nil
            current = nil
            return
        }
        let r = RollStore(folder: selectedRoll)
        // Film-type detection finishing for the open frame, before the user touched it.
        r.onDefaultsDetected = { [weak self] frame, s, before in
            guard let self, self.current == frame,
                  self.editor.settings == EditSettings() || self.editor.settings == before else { return }
            self.editor.replaceSettings(s, record: false)
        }
        roll = r
        selection = []
        current = r.frames.first
        if let c = current { selection = [c] }
        r.detectDefaults(queue: background)
    }

    private func openCurrent() {
        guard let roll, let current else {
            editor.open(nil, settings: EditSettings())
            return
        }
        editor.open(current, settings: roll.settings(for: current))
    }

    // MARK: Frames

    func select(_ frame: FrameRef, command: Bool, shift: Bool) {
        guard let roll else { return }
        if shift, let cur = current, let a = roll.frames.firstIndex(of: cur), let b = roll.frames.firstIndex(of: frame) {
            selection.formUnion(roll.frames[min(a, b)...max(a, b)])
            current = frame
        } else if command {
            if selection.contains(frame), selection.count > 1 {
                selection.remove(frame)
                if current == frame { current = selection.first }
            } else {
                selection.insert(frame)
                current = frame
            }
        } else {
            selection = [frame]
            current = frame
        }
    }

    func selectAll() {
        guard let roll else { return }
        selection = Set(roll.frames)
    }

    func step(_ delta: Int) {
        guard let roll, let cur = current, let i = roll.frames.firstIndex(of: cur) else { return }
        let j = i + delta
        guard roll.frames.indices.contains(j) else { return }
        select(roll.frames[j], command: false, shift: false)
    }

    /// Auto-crops (and straightens) the current frame, and every other selected frame in the background.
    /// On 35 mm film the camera's sprocket puts every frame of a roll at the same place against the
    /// perforations: once frames with clear gaps between them agree on it, frames placed elsewhere
    /// (thin or blank frames, whose gaps hardly show) are placed again there.
    func autoCropSelection() {
        guard let roll else { return }
        let frames = [current].compactMap { $0 } + selection.filter { $0 != current }.sorted { $0.key < $1.key }
        guard !frames.isEmpty else { return }
        let known = roll.perforationOffset
        var pending = frames.count
        var misses = 0
        var found: [FrameRef: AutoCrop.Result] = [:]

        func apply(_ frame: FrameRef, _ r: AutoCrop.Result) {
            if frame == current {
                editor.applyAutoCrop(r)
            } else {
                applyToOther(frame, in: roll) { old in
                    var ns = old
                    ns.straighten = r.straighten
                    ns.crop = r.crop
                    return ns
                }
            }
        }
        func run(_ frame: FrameRef, offset: Double?, done: @escaping (AutoCrop.Result?) -> Void) {
            autoCropping += 1
            if frame == current, let r = editor.autoCropResult(offset: offset) {
                r { result in
                    self.autoCropping -= 1
                    done(result)
                }
                return
            }
            let s = roll.settings(for: frame)
            background.addOperation {
                let result = Pipeline.decodePreview(frame.url, maxDim: 1200, colourNegative: s.mode == .colorNegative)
                    .flatMap { AutoCrop.run(source: $0, settings: s, offset: offset) }
                DispatchQueue.main.async {
                    self.autoCropping -= 1
                    done(result)
                }
            }
        }
        func finished() {
            if misses > 0 {
                editor.flash(frames.count == 1 ? "No frame edge found" : "No frame edge found in \(misses) of the selected frames")
            }
            // Learned from this batch: place the frames that are off the roll's offset again.
            guard known == nil, let offset = roll.perforationOffset else { return }
            for (frame, r) in found where AutoCrop.disagrees(r, with: offset) {
                run(frame, offset: offset) { result in
                    guard self.roll === roll, let result else { return }
                    roll.perforationFindings[frame.key] = result
                    apply(frame, result)
                }
            }
        }
        for frame in frames {
            run(frame, offset: known) { result in
                pending -= 1
                guard self.roll === roll else { return }
                if let result {
                    found[frame] = result
                    if result.offset != nil { roll.perforationFindings[frame.key] = result }
                    apply(frame, result)
                } else {
                    misses += 1
                }
                if pending == 0 { finished() }
            }
        }
    }

    /// Finds every frame on the selected scans (a sheet of strips from a flatbed, a strip on a
    /// light table). Each frame becomes its own entry in the roll, straightened and cropped:
    /// the first keeps the scan's entry, the rest are virtual copies of it. Splitting a scan
    /// again replaces its earlier copies.
    func splitCurrentIntoFrames() {
        guard let roll, let cur = current else { return }
        var scans: [FrameRef] = []
        for f in [cur] + roll.frames.filter({ selection.contains($0) }) {
            let scan = FrameRef(url: f.url)
            if !scans.contains(scan) { scans.append(scan) }
        }
        editor.flash(scans.count == 1 ? "Looking for frames…" : "Looking for frames in \(scans.count) scans…")
        var pending = scans.count
        var created: [FrameRef] = []
        var total = 0
        splitting += scans.count
        for scan in scans {
            let base = scan == current ? editor.settings : roll.settings(for: scan)
            background.addOperation {
                let frames = Pipeline.decodePreview(scan.url).map { FrameDetector.splitFrames(source: $0, settings: base) } ?? []
                DispatchQueue.main.async {
                    self.splitting -= 1
                    pending -= 1
                    defer {
                        if pending == 0, self.roll === roll {
                            if !created.isEmpty { self.selection = Set(created) }
                            self.editor.flash(total == 0 ? "No frames found"
                                : scans.count == 1 ? (total == 1 ? "Found one frame" : "Split into \(total) frames")
                                : "Split \(scans.count) scans into \(total) frames")
                        }
                    }
                    guard self.roll === roll, let first = frames.first else { return }
                    // Earlier copies of this scan are replaced.
                    for old in roll.frames where old.url == scan.url && old.copy > 0 {
                        if self.current == old { self.current = scan }
                        roll.removeCopy(old)
                    }
                    func settings(_ f: FrameDetector.SheetFrame) -> EditSettings {
                        var s = base
                        s.straighten = f.straighten
                        s.crop = f.crop
                        return s
                    }
                    if scan == self.current {
                        self.editor.settings = settings(first)
                    } else {
                        self.applyToOther(scan, in: roll) { _ in settings(first) }
                    }
                    created.append(scan)
                    for f in frames.dropFirst() { created.append(roll.addCopy(of: scan, settings: settings(f))) }
                    total += frames.count
                }
            }
        }
    }

    func duplicateCurrent() {
        guard let roll, let cur = current else { return }
        let copy = roll.addCopy(of: cur, settings: editor.settings)
        select(copy, command: false, shift: false)
    }

    /// Removes a virtual copy (the scan file itself is never touched).
    func removeCopy(_ frame: FrameRef) {
        guard let roll, frame.copy > 0 else { return }
        let i = roll.frames.firstIndex(of: frame) ?? 0
        roll.removeCopy(frame)
        selection.remove(frame)
        if current == frame {
            current = roll.frames.indices.contains(i - 1) ? roll.frames[i - 1] : roll.frames.first
            if let c = current { selection = [c] }
        }
    }

    func copySettings() { clipboard = editor.settings }

    /// Applies the clipboard's adjustments (not geometry) to every selected frame.
    func pasteSettings() {
        guard let clipboard else { return }
        apply(to: selection.isEmpty ? Set([current].compactMap { $0 }) : selection) { $0.pastingAdjustments(from: clipboard) }
    }

    /// Copies the current frame's adjustments to the rest of the selection.
    func syncToSelection() {
        let src = editor.settings
        apply(to: selection) { $0.pastingAdjustments(from: src) }
    }

    /// Copies the current frame's adjustments to every frame of the roll.
    func syncToRoll() {
        guard let roll else { return }
        let src = editor.settings
        apply(to: Set(roll.frames)) { $0.pastingAdjustments(from: src) }
        editor.flash("Applied to all \(roll.frames.count) frames")
    }

    /// Locks the current frame's measured colour balance and levels, and applies them to the selection.
    func lockBalanceToSelection() {
        guard let lv = editor.currentLevels else { return }
        let a = lv.array
        apply(to: selection.union([current].compactMap { $0 })) { var s = $0; s.fixedLevels = a; return s }
    }

    /// Sets the film stock for the current frame and the selection (a roll is usually one film).
    /// Frames whose film type or stock differs from what the film edge says.
    var rollDisagreesWithEdge: Bool {
        guard let roll else { return false }
        return roll.frames.contains { f in
            let s = f == current ? editor.settings : roll.settings(for: f)
            guard let d = roll.edgeDefaults(for: f, colourNegative: s.mode == .colorNegative) else { return false }
            return s.mode != d.mode || (d.mode == .colorNegative && s.film != d.film)
        }
    }

    /// Gives every frame the stock its film edge names, or the nearest edge naming one of the
    /// frame's kind (colour or not: a neighbour never switches that). Mirroring is left alone:
    /// it would move crops already set.
    func useEdgeStocks() {
        guard let roll else { return }
        for f in roll.frames {
            let s = f == current ? editor.settings : roll.settings(for: f)
            guard let d = roll.edgeDefaults(for: f, colourNegative: s.mode == .colorNegative) else { continue }
            apply(to: [f]) { var s = $0; s.mode = d.mode; if d.mode == .colorNegative { s.film = d.film }; return s }
        }
    }

    func setFilm(_ id: String) {
        apply(to: selection.union([current].compactMap { $0 })) { var s = $0; s.film = id; return s }
    }

    func unlockBalance() {
        apply(to: selection.union([current].compactMap { $0 })) { var s = $0; s.fixedLevels = nil; return s }
    }

    func resetCurrent() {
        guard current != nil else { return }
        // The film type and stock are facts about the film, not edits.
        var s = EditSettings(mode: editor.settings.mode)
        s.film = editor.settings.film
        editor.settings = s
    }

    private func apply(to frames: Set<FrameRef>, _ f: (EditSettings) -> EditSettings) {
        guard let roll else { return }
        for frame in frames {
            if frame == current {
                editor.replaceSettings(f(editor.settings), record: true)
            } else {
                applyToOther(frame, in: roll, f)
            }
        }
    }

    /// Changes a frame that isn't open, keeping an undo step for when it is.
    private func applyToOther(_ frame: FrameRef, in roll: RollStore, _ f: (EditSettings) -> EditSettings) {
        let old = roll.settings(for: frame)
        let new = f(old)
        guard new != old else { return }
        editor.recordHistory(old, for: frame, coalesce: false)
        roll.set(new, for: frame)
    }

    // MARK: Camera

    /// Takes a picture with the tethered camera and adds it to the open roll (or a new roll for
    /// today). The new frame starts from the settings of the frame on screen (same film), less its
    /// crop and straightening, and is auto-cropped when that's on.
    func captureFromCamera() {
        guard tether.isReady, !capturing else {
            NSLog("Negativ capture skipped: %@ capturing %d", String(describing: tether.status), capturing ? 1 : 0)
            return
        }
        let folder: URL
        if let roll {
            folder = roll.folder
        } else {
            let f = DateFormatter()
            f.dateFormat = "yyyy-MM-dd"
            folder = libraryRoot.appendingPathComponent("\(f.string(from: Date())) Capture")
        }
        let base: EditSettings? = {
            guard let roll, let ref = current ?? roll.frames.last, roll.hasSettings(ref) else { return nil }
            var s = roll.settings(for: ref)
            s.crop = .full
            s.straighten = 0
            return s
        }()
        capturing = true
        Task {
            do {
                let shots = try await tether.capture()
                // RAW+JPEG: the RAW is the scan; the JPEG would only be the same frame again.
                let raws = shots.filter { Pipeline.isRaw(URL(fileURLWithPath: $0.name)) }
                var saved: [URL] = []
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
                for shot in raws.isEmpty ? shots : raws {
                    let url = Self.freeName(shot.name, in: folder)
                    try shot.data.write(to: url)
                    saved.append(url)
                }
                let files = saved
                await MainActor.run {
                    self.live.didCapture()
                    self.added(files, in: folder, settings: base)
                }
            } catch {
                NSLog("Negativ capture failed: %@", error.localizedDescription)
                await MainActor.run {
                    self.capturing = false
                    self.editor.flash(error.localizedDescription)
                }
            }
        }
    }

    private func added(_ files: [URL], in folder: URL, settings base: EditSettings?) {
        capturing = false
        if roll?.folder.standardizedFileURL != folder.standardizedFileURL {
            refreshRolls()
            selectedRoll = folder.standardizedFileURL
        }
        guard let roll else { return }
        roll.reload()
        let frames = files.map { FrameRef(url: $0) }.filter { roll.frames.contains($0) }
        guard let first = frames.first else { return }
        for f in frames {
            if let base { roll.set(base, for: f) }
        }
        if base == nil { roll.detectDefaults(queue: background) }
        current = first
        selection = [first]
        if autoCropCaptures { autoCropSelection() }
    }

    /// `name` in `folder`, numbered if a file of that name is already there.
    private static func freeName(_ name: String, in folder: URL) -> URL {
        let url = folder.appendingPathComponent(name)
        guard FileManager.default.fileExists(atPath: url.path) else { return url }
        let stem = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        for n in 2... {
            let u = folder.appendingPathComponent("\(stem)-\(n)").appendingPathExtension(ext)
            if !FileManager.default.fileExists(atPath: u.path) { return u }
        }
        return url
    }

    // MARK: Keyboard

    private func installKeyMonitor() {
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] e in
            guard let self else { return e }
            if NSApp.keyWindow?.firstResponder is NSText { return e }
            if self.importSource != nil || self.showExport { return e }
            let mods = e.modifierFlags.intersection([.command, .control, .option, .shift])
            if mods == .command, e.charactersIgnoringModifiers?.lowercased() == "a" {
                self.selectAll()
                return nil
            }
            if !mods.intersection([.command, .control, .option]).isEmpty { return e }
            let ed = self.editor
            switch e.keyCode {
            case 123: self.step(-1); return nil          // ←
            case 124: self.step(1); return nil           // →
            case 48:                                     // tab / shift-tab
                self.step(mods.contains(.shift) ? -1 : 1)
                return nil
            case 49:                                     // space: shoot
                if self.tether.isReady { self.captureFromCamera(); return nil }
                return e
            case 36, 76, 53:                             // return, enter, escape
                if ed.tool != .none { ed.tool = .none; return nil }
                if e.keyCode == 53, self.live.isOn { self.live.isOn = false; return nil }
                return e
            default: break
            }
            if self.tether.cameraName != nil {
                switch e.charactersIgnoringModifiers?.lowercased() {
                case "l": self.live.isOn.toggle(); return nil
                case "p" where self.live.isOn:
                    let all = LiveViewModel.Peaking.allCases
                    self.live.peaking = all[((all.firstIndex(of: self.live.peaking) ?? 0) + 1) % all.count]
                    return nil
                case "m" where self.live.isOn: self.live.stepRatio(); return nil
                default: break
                }
            }
            switch e.charactersIgnoringModifiers?.lowercased() {
            case "c": ed.tool = ed.tool == .crop ? .none : .crop
            case "b": ed.tool = ed.tool == .pickBase ? .none : .pickBase
            case "w": ed.tool = ed.tool == .pickNeutral ? .none : .pickNeutral
            case "n": ed.showNegative.toggle()
            case "a": self.autoCropSelection()
            case "r": ed.resetCrop()
            case "i": ed.toggleInversion()
            default: return e
            }
            return nil
        }
    }
}
