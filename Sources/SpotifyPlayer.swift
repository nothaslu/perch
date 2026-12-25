import AppKit
import Combine

/// Follows Spotify through the notifications it broadcasts, and controls it with Apple events.
final class SpotifyPlayer: ObservableObject {
    struct Track: Equatable {
        var id: String
        var title: String
        var artist: String
        var album: String
        var duration: Double // seconds
    }

    @Published private(set) var track: Track?
    @Published private(set) var isPlaying = false
    @Published private(set) var isRunning = false
    @Published private(set) var artwork: NSImage?
    @Published private(set) var accent = NSColor.white
    /// True once macOS has refused us permission to control Spotify.
    @Published private(set) var controlDenied = false

    static let bundleID = "com.spotify.client"

    private var anchorPosition = 0.0
    private var anchorDate = Date()
    private var artworkURL: URL?
    private let queue = DispatchQueue(label: "perch.spotify") // Apple events block, so never on main

    init() {
        DistributedNotificationCenter.default().addObserver(
            self, selector: #selector(playbackChanged(_:)),
            name: Notification.Name("com.spotify.client.PlaybackStateChanged"), object: nil,
            suspensionBehavior: .deliverImmediately)

        let workspace = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.didLaunchApplicationNotification, NSWorkspace.didTerminateApplicationNotification] {
            workspace.addObserver(forName: name, object: nil, queue: .main) { [weak self] note in
                let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication
                guard app?.bundleIdentifier == Self.bundleID else { return }
                if name == NSWorkspace.didTerminateApplicationNotification { self?.reset() } else { self?.isRunning = true }
            }
        }
        refresh()
    }

    func position(at date: Date) -> Double {
        let raw = isPlaying ? anchorPosition + date.timeIntervalSince(anchorDate) : anchorPosition
        return min(max(0, raw), track?.duration ?? 0)
    }

    // MARK: Reading

    @objc private func playbackChanged(_ note: Notification) {
        guard let info = note.userInfo else { return }
        let state = info["Player State"] as? String
        if state == "Stopped" { track = nil; isPlaying = false; artwork = nil; return }

        isRunning = true
        let updated = Track(id: info["Track ID"] as? String ?? "",
                            title: info["Name"] as? String ?? "",
                            artist: info["Artist"] as? String ?? "",
                            album: info["Album"] as? String ?? "",
                            duration: (info["Duration"] as? NSNumber)?.doubleValue ?? 0).normalised
        if updated != track { track = updated }
        isPlaying = state == "Playing"
        setAnchor((info["Playback Position"] as? NSNumber)?.doubleValue ?? 0)
        refresh() // artwork is only available through an Apple event
    }

    func refresh() { refresh(attempt: 0) }

    private func refresh(attempt: Int) {
        queue.async { [weak self] in
            guard let self else { return }
            guard let target = SpotifyEvents.target() else {
                DispatchQueue.main.async { self.reset() }
                return
            }
            DispatchQueue.main.async { self.isRunning = true }
            let allowed = SpotifyEvents.askPermission(target)
            DispatchQueue.main.async { self.controlDenied = !allowed }
            guard allowed else { return }

            func text(_ code: String) -> String? { SpotifyEvents.get(code, ofTrackFrom: target)?.stringValue }

            // While Spotify is starting up it can take seconds to answer. No answer means try again, not "stopped".
            guard let state = SpotifyEvents.get("pPlS", from: target)?.enumCodeValue else { return self.retry(attempt) }
            guard state == fourCC("kPSP") || state == fourCC("kPSp") else {
                DispatchQueue.main.async { self.track = nil; self.isPlaying = false; self.artwork = nil }
                return
            }
            guard let id = text("ID  "), let title = text("pnam"),
                  let duration = SpotifyEvents.get("pDur", ofTrackFrom: target)?.doubleValue,
                  let position = SpotifyEvents.get("pPos", from: target)?.doubleValue else { return self.retry(attempt) }
            let track = Track(id: id, title: title, artist: text("pArt") ?? "", album: text("pAlb") ?? "",
                              duration: duration).normalised
            let art = text("aUrl")

            DispatchQueue.main.async {
                if track != self.track { self.track = track }
                self.isPlaying = state == fourCC("kPSP")
                self.setAnchor(position)
                self.loadArtwork(art ?? "")
            }
        }
    }

    private func retry(_ attempt: Int) {
        guard attempt < 8 else { return }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { [weak self] in self?.refresh(attempt: attempt + 1) }
    }

    private func setAnchor(_ position: Double) {
        anchorPosition = position
        anchorDate = Date()
        objectWillChange.send()
    }

    private func reset() {
        isRunning = false
        isPlaying = false
        track = nil
        artwork = nil
        artworkURL = nil
        accent = .white
    }

    private func loadArtwork(_ address: String) {
        guard let url = URL(string: address.replacingOccurrences(of: "http://", with: "https://")), url.scheme == "https" else {
            artwork = nil
            artworkURL = nil
            accent = .white
            return
        }
        guard url != artworkURL || artwork == nil else { return }
        artworkURL = url
        URLSession.shared.dataTask(with: url) { [weak self] data, _, _ in
            guard let data, let image = NSImage(data: data) else { return }
            let accent = image.vividColor ?? .white
            DispatchQueue.main.async {
                guard let self, self.artworkURL == url else { return } // the track moved on meanwhile
                self.artwork = image
                self.accent = accent
            }
        }.resume()
    }

    // MARK: Controlling

    func togglePlay() {
        let now = position(at: Date())
        isPlaying.toggle()
        setAnchor(now)
        send("PlPs")
    }

    func next() { send("Next") }
    func previous() { send("Prev") }

    func seek(to seconds: Double) {
        setAnchor(seconds)
        queue.async {
            guard let target = SpotifyEvents.target() else { return }
            SpotifyEvents.setPosition(seconds, on: target)
        }
    }

    func openSpotify() {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: Self.bundleID) else { return }
        NSWorkspace.shared.openApplication(at: url, configuration: .init())
    }

    private func send(_ command: String) {
        queue.async {
            guard let target = SpotifyEvents.target() else { return }
            SpotifyEvents.command(command, on: target)
        }
    }
}

private extension SpotifyPlayer.Track {
    /// Spotify reports milliseconds, although its dictionary says seconds.
    var normalised: Self {
        var copy = self
        copy.duration /= 1000
        return copy
    }
}

func fourCC(_ code: String) -> FourCharCode {
    code.utf8.prefix(4).reduce(0) { $0 << 8 | FourCharCode($1) }
}

/// The few Apple events we need. Codes come from Spotify.app/Contents/Resources/Spotify.sdef.
private enum SpotifyEvents {
    static func target() -> NSAppleEventDescriptor? {
        NSRunningApplication.runningApplications(withBundleIdentifier: SpotifyPlayer.bundleID).first
            .map { NSAppleEventDescriptor(processIdentifier: $0.processIdentifier) }
    }

    /// Shows the system prompt the first time and waits for the answer.
    static func askPermission(_ target: NSAppleEventDescriptor) -> Bool {
        AEDeterminePermissionToAutomateTarget(target.aeDesc, typeWildCard, typeWildCard, true) == noErr
    }

    static func get(_ property: String, from target: NSAppleEventDescriptor) -> NSAppleEventDescriptor? {
        read(specifier(property), target)
    }

    static func get(_ property: String, ofTrackFrom target: NSAppleEventDescriptor) -> NSAppleEventDescriptor? {
        read(specifier(property, of: specifier("pTrk")), target)
    }

    static func command(_ id: String, on target: NSAppleEventDescriptor) {
        send(event("spfy", id, target))
    }

    static func setPosition(_ seconds: Double, on target: NSAppleEventDescriptor) {
        let set = event("core", "setd", target)
        set.setParam(specifier("pPos"), forKeyword: fourCC("----"))
        set.setParam(NSAppleEventDescriptor(double: seconds), forKeyword: fourCC("data"))
        send(set)
    }

    private static func read(_ object: NSAppleEventDescriptor, _ target: NSAppleEventDescriptor) -> NSAppleEventDescriptor? {
        let get = event("core", "getd", target)
        get.setParam(object, forKeyword: fourCC("----"))
        return send(get)?.paramDescriptor(forKeyword: fourCC("----"))
    }

    private static func event(_ suite: String, _ id: String, _ target: NSAppleEventDescriptor) -> NSAppleEventDescriptor {
        NSAppleEventDescriptor(eventClass: fourCC(suite), eventID: fourCC(id), targetDescriptor: target,
                               returnID: AEReturnID(kAutoGenerateReturnID), transactionID: AETransactionID(kAnyTransactionID))
    }

    @discardableResult
    private static func send(_ event: NSAppleEventDescriptor) -> NSAppleEventDescriptor? {
        try? event.sendEvent(options: [.waitForReply, .neverInteract], timeout: 2)
    }

    private static func specifier(_ property: String, of container: NSAppleEventDescriptor = .null()) -> NSAppleEventDescriptor {
        let record = NSAppleEventDescriptor.record()
        record.setDescriptor(NSAppleEventDescriptor(typeCode: fourCC("prop")), forKeyword: fourCC("want"))
        record.setDescriptor(NSAppleEventDescriptor(enumCode: fourCC("prop")), forKeyword: fourCC("form"))
        record.setDescriptor(NSAppleEventDescriptor(typeCode: fourCC(property)), forKeyword: fourCC("seld"))
        record.setDescriptor(container, forKeyword: fourCC("from"))
        return record.coerce(toDescriptorType: fourCC("obj ")) ?? record
    }
}

private extension NSImage {
    /// The cover's dominant colourful tone, lifted so it stays readable on black.
    var vividColor: NSColor? {
        let side = 24
        guard let cg = cgImage(forProposedRect: nil, context: nil, hints: nil),
              let context = CGContext(data: nil, width: side, height: side, bitsPerComponent: 8, bytesPerRow: side * 4,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!,
                                      bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { return nil }
        context.draw(cg, in: CGRect(x: 0, y: 0, width: side, height: side))
        guard let pixels = context.data?.assumingMemoryBound(to: UInt8.self) else { return nil }

        var red = 0.0, green = 0.0, blue = 0.0, total = 0.0
        for i in 0..<(side * side) {
            let r = Double(pixels[i * 4]) / 255, g = Double(pixels[i * 4 + 1]) / 255, b = Double(pixels[i * 4 + 2]) / 255
            let high = max(r, g, b), low = min(r, g, b)
            let weight = (high - low) * high + 0.001 // colourful, bright pixels count most
            red += r * weight; green += g * weight; blue += b * weight; total += weight
        }
        let mean = NSColor(srgbRed: red / total, green: green / total, blue: blue / total, alpha: 1)
        return NSColor(hue: mean.hueComponent, saturation: min(mean.saturationComponent, 0.7),
                       brightness: max(mean.brightnessComponent, 0.85), alpha: 1)
    }
}
