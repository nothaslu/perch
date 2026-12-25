import SwiftUI

/// The notch outline: flat top flaring into the screen edge, rounded bottom corners.
struct NotchShape: Shape {
    static let closedEar: CGFloat = 6

    var ear: CGFloat
    var corner: CGFloat

    var animatableData: AnimatablePair<CGFloat, CGFloat> {
        get { .init(ear, corner) }
        set { ear = newValue.first; corner = newValue.second }
    }

    func path(in rect: CGRect) -> Path {
        var path = Path()
        let left = rect.minX + ear, right = rect.maxX - ear
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addQuadCurve(to: CGPoint(x: left, y: rect.minY + ear), control: CGPoint(x: left, y: rect.minY))
        path.addLine(to: CGPoint(x: left, y: rect.maxY - corner))
        path.addQuadCurve(to: CGPoint(x: left + corner, y: rect.maxY), control: CGPoint(x: left, y: rect.maxY))
        path.addLine(to: CGPoint(x: right - corner, y: rect.maxY))
        path.addQuadCurve(to: CGPoint(x: right, y: rect.maxY - corner), control: CGPoint(x: right, y: rect.maxY))
        path.addLine(to: CGPoint(x: right, y: rect.minY + ear))
        path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY), control: CGPoint(x: right, y: rect.minY))
        path.closeSubpath()
        return path
    }
}

struct NotchRootView: View {
    private enum Phase { case closed, hinting, open }

    unowned let controller: NotchController
    @EnvironmentObject private var model: NotchModel
    @EnvironmentObject private var spotify: SpotifyPlayer
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Namespace private var cover // the album cover travels between the closed and open layouts

    var body: some View {
        let phase: Phase = model.isOpen ? .open : (model.isHinting ? .hinting : .closed)
        let wings = model.showBesideNotch && spotify.isPlaying && spotify.track != nil
        let size = bodySize(phase, wings: wings)
        let shape = outline(phase, wings: wings)

        ZStack(alignment: .top) {
            if phase == .open {
                OpenView(controller: controller, cover: cover)
                    .frame(width: NotchModel.openBody.width, height: NotchModel.openBody.height)
                    // Sections bring themselves in; on the way out everything clears before the shape shuts.
                    .transition(.asymmetric(insertion: .identity, removal: .opacity.animation(.easeOut(duration: 0.13))))
            } else if wings {
                WingsView(cover: cover)
                    .transition(.opacity.animation(.easeOut(duration: 0.18)))
            }
            if phase == .hinting {
                HintLine(color: Color(nsColor: spotify.accent))
                    .padding(.bottom, 3.5)
                    .frame(maxHeight: .infinity, alignment: .bottom)
                    .transition(.opacity.animation(.easeOut(duration: 0.12)))
            }
        }
        .frame(width: size.width, height: size.height, alignment: .top)
        .padding(.horizontal, shape.ear)
        .clipShape(shape)
        .background(shape.fill(.black).shadow(color: .black.opacity(phase == .open ? 0.45 : 0), radius: 14, y: 6))
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .animation(motion(into: phase), value: phase)
        .animation(.easeInOut(duration: 0.25), value: wings)
        .environment(\.colorScheme, .dark)
    }

    private func bodySize(_ phase: Phase, wings: Bool) -> CGSize {
        if phase == .open { return NotchModel.openBody }
        let growth = phase == .hinting ? NotchModel.hintGrowth : .zero
        return CGSize(width: model.notchSize.width + (wings ? NotchModel.wing * 2 : 0) + growth.width * 2,
                      height: model.notchSize.height + growth.height)
    }

    private func outline(_ phase: Phase, wings: Bool) -> NotchShape {
        switch phase {
        case .open: NotchShape(ear: 10, corner: 26)
        case .hinting: NotchShape(ear: NotchShape.closedEar, corner: 14)
        case .closed: NotchShape(ear: wings ? NotchShape.closedEar : 0, corner: 10)
        }
    }

    private func motion(into phase: Phase) -> Animation {
        if reduceMotion { return .easeOut(duration: 0.15) }
        switch phase {
        case .hinting: return .spring(duration: 0.4, bounce: 0.35) // a small nudge
        case .open: return .spring(duration: 0.5, bounce: 0.22)    // the pop
        case .closed: return .spring(duration: 0.36, bounce: 0)    // tucks away without wobbling
        }
    }
}

/// Fills from the middle during the last second before the notch opens.
private struct HintLine: View {
    let color: Color
    @State private var full = false

    var body: some View {
        ZStack {
            Capsule().fill(.white.opacity(0.2))
            Capsule().fill(color).frame(width: full ? 92 : 3)
        }
        .frame(width: 92, height: 3)
        .onAppear {
            withAnimation(.linear(duration: NotchModel.openDelay - NotchModel.hintDelay)) { full = true }
        }
    }
}

/// Brings a section in just behind the expanding shape.
private struct Reveal: ViewModifier {
    let delay: Double
    @State private var shown = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    func body(content: Content) -> some View {
        let travels = !shown && !reduceMotion
        content
            .opacity(shown ? 1 : 0)
            .blur(radius: travels ? 7 : 0)
            .scaleEffect(travels ? 0.95 : 1, anchor: .top)
            .offset(y: travels ? -12 : 0)
            .onAppear {
                withAnimation(reduceMotion ? .easeOut(duration: 0.15) : .spring(duration: 0.42, bounce: 0.12).delay(delay)) {
                    shown = true
                }
            }
    }
}

private extension View {
    func reveal(after delay: Double) -> some View { modifier(Reveal(delay: delay)) }
}

/// Closed state while music plays: cover on the left of the notch, moving bars on the right.
private struct WingsView: View {
    let cover: Namespace.ID
    @EnvironmentObject private var model: NotchModel
    @EnvironmentObject private var spotify: SpotifyPlayer

    var body: some View {
        HStack {
            Artwork(image: spotify.artwork, corner: 5)
                .matchedGeometryEffect(id: "cover", in: cover)
                .frame(width: 20, height: 20)
            Spacer()
            SoundBars(color: spotify.accent).frame(width: 16, height: 13)
        }
        .padding(.horizontal, 9)
        .frame(height: model.notchSize.height)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(spotify.track.map { "Playing \($0.title) by \($0.artist)" } ?? "")
    }
}

private struct OpenView: View {
    unowned let controller: NotchController
    let cover: Namespace.ID
    @EnvironmentObject private var model: NotchModel

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                IconButton(symbol: "ellipsis", label: "Perch options", size: 13) { controller.showMenu() }
            }
            .padding(.horizontal, 14)
            .frame(height: model.notchSize.height)
            .reveal(after: 0.26)

            HStack(alignment: .top, spacing: 20) {
                NowPlayingView(cover: cover).frame(width: 222)
                Rectangle().fill(.white.opacity(0.1)).frame(width: 1).reveal(after: 0.12)
                VStack(alignment: .leading, spacing: 12) {
                    ShelfRow(controller: controller).reveal(after: 0.1)
                    ScreenshotRow(controller: controller).reveal(after: 0.16)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .padding(.horizontal, 22)
            .padding(.top, 4)
            .padding(.bottom, 18)
        }
        .foregroundStyle(.white)
    }
}

// MARK: - Now playing

private struct NowPlayingView: View {
    let cover: Namespace.ID
    @EnvironmentObject private var spotify: SpotifyPlayer

    var body: some View {
        if let track = spotify.track {
            VStack(spacing: 0) {
                HStack(spacing: 12) {
                    Button { spotify.openSpotify() } label: {
                        Artwork(image: spotify.artwork, corner: 9)
                            .matchedGeometryEffect(id: "cover", in: cover)
                            .frame(width: 68, height: 68)
                    }
                    .buttonStyle(.plain)
                    .zIndex(1) // passes in front of the title on its way in
                    .help("Open Spotify")
                    VStack(alignment: .leading, spacing: 2) {
                        Text(track.title).font(.system(size: 14, weight: .semibold)).lineLimit(2)
                            .fixedSize(horizontal: false, vertical: true)
                        Text(track.artist).font(.system(size: 12)).foregroundStyle(.white.opacity(0.65)).lineLimit(1)
                    }
                    .help("\(track.title)\n\(track.artist)\n\(track.album)")
                    .reveal(after: 0.2)
                    Spacer(minLength: 0)
                }
                Spacer(minLength: 8)
                ProgressBar(duration: track.duration).reveal(after: 0.16)
                Spacer(minLength: 6)
                if spotify.controlDenied {
                    PermissionButton(text: "Allow Spotify controls", pane: "Privacy_Automation").reveal(after: 0.2)
                } else {
                    HStack(spacing: 18) {
                        IconButton(symbol: "backward.fill", label: "Previous track", size: 15) { spotify.previous() }
                        IconButton(symbol: spotify.isPlaying ? "pause.fill" : "play.fill",
                                   label: spotify.isPlaying ? "Pause" : "Play", size: 21) { spotify.togglePlay() }
                        IconButton(symbol: "forward.fill", label: "Next track", size: 15) { spotify.next() }
                    }
                    .reveal(after: 0.2)
                }
            }
        } else {
            VStack(alignment: .leading, spacing: 0) {
                HStack(spacing: 12) {
                    Artwork(image: nil, corner: 9).frame(width: 68, height: 68)
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Nothing playing").font(.system(size: 14, weight: .semibold))
                        Text(spotify.isRunning ? "Press play in Spotify" : "Spotify is closed")
                            .font(.system(size: 12)).foregroundStyle(.white.opacity(0.65))
                    }
                }
                Spacer(minLength: 0)
                if spotify.controlDenied {
                    PermissionButton(text: "Allow Spotify controls", pane: "Privacy_Automation")
                } else {
                    PillButton(text: "Open Spotify") { spotify.openSpotify() }
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .reveal(after: 0.05)
        }
    }
}

private struct Artwork: View {
    let image: NSImage?
    let corner: CGFloat

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().scaledToFill()
            } else {
                Color.white.opacity(0.1)
                GeometryReader { box in
                    Image(systemName: "music.note")
                        .font(.system(size: box.size.width * 0.4))
                        .foregroundStyle(.white.opacity(0.4))
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: corner, style: .continuous))
    }
}

private struct ProgressBar: View {
    let duration: Double
    @EnvironmentObject private var spotify: SpotifyPlayer
    @State private var dragged: Double? // 0...1 while scrubbing

    var body: some View {
        TimelineView(.periodic(from: .now, by: 0.5)) { timeline in
            let position = dragged.map { $0 * duration } ?? spotify.position(at: timeline.date)
            VStack(spacing: 3) {
                GeometryReader { box in
                    ZStack(alignment: .leading) {
                        Capsule().fill(.white.opacity(0.18))
                        Capsule().fill(Color(nsColor: spotify.accent))
                            .frame(width: duration > 0 ? box.size.width * position / duration : 0)
                    }
                    .frame(height: 5)
                    .frame(maxHeight: .infinity)
                    .contentShape(Rectangle())
                    .gesture(DragGesture(minimumDistance: 0)
                        .onChanged { dragged = min(max(0, $0.location.x / box.size.width), 1) }
                        .onEnded { _ in
                            if let dragged { spotify.seek(to: dragged * duration) }
                            dragged = nil
                        })
                }
                .frame(height: 12)
                HStack {
                    Text(clock(position))
                    Spacer()
                    Text(clock(duration))
                }
                .font(.system(size: 10).monospacedDigit())
                .foregroundStyle(.white.opacity(0.55))
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Track position")
        .accessibilityValue(clock(spotify.position(at: Date())))
    }

    private func clock(_ seconds: Double) -> String {
        let whole = Int(seconds)
        return whole >= 3600 ? String(format: "%d:%02d:%02d", whole / 3600, whole / 60 % 60, whole % 60)
            : String(format: "%d:%02d", whole / 60, whole % 60)
    }
}

/// Bars that suggest sound; they don't follow the audio. Core Animation runs them, so they cost almost no CPU.
private struct SoundBars: NSViewRepresentable {
    let color: NSColor

    func makeNSView(context: Context) -> BarsView { BarsView() }
    func updateNSView(_ view: BarsView, context: Context) { view.color = color }

    final class BarsView: NSView {
        private let bars = (0..<4).map { _ in CALayer() }
        var color = NSColor.white { didSet { bars.forEach { $0.backgroundColor = color.cgColor } } }

        override init(frame: NSRect) {
            super.init(frame: frame)
            wantsLayer = true
            bars.forEach { layer?.addSublayer($0) }
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func layout() {
            super.layout()
            let width: CGFloat = 2.5
            let gap = (bounds.width - width * 4) / 3
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for (i, bar) in bars.enumerated() {
                bar.bounds = CGRect(x: 0, y: 0, width: width, height: bounds.height)
                bar.position = CGPoint(x: width / 2 + CGFloat(i) * (width + gap), y: bounds.midY)
                bar.cornerRadius = width / 2
                bar.backgroundColor = color.cgColor
            }
            CATransaction.commit()
            animate()
        }

        override func viewDidMoveToWindow() { super.viewDidMoveToWindow(); animate() }

        private func animate() {
            guard window != nil else { return }
            let still = NSWorkspace.shared.accessibilityDisplayShouldReduceMotion
            for (bar, (low, seconds)) in zip(bars, [(0.35, 0.42), (0.2, 0.31), (0.45, 0.37), (0.25, 0.48)]) {
                bar.removeAllAnimations()
                bar.transform = CATransform3DMakeScale(1, 0.6, 1)
                if still { continue }
                let animation = CABasicAnimation(keyPath: "transform.scale.y")
                animation.fromValue = low
                animation.toValue = 1
                animation.duration = seconds
                animation.autoreverses = true
                animation.repeatCount = .infinity
                animation.timingFunction = CAMediaTimingFunction(name: .easeInEaseOut)
                bar.add(animation, forKey: "bounce")
            }
        }
    }
}

// MARK: - Shelf

private struct ShelfRow: View {
    unowned let controller: NotchController
    @EnvironmentObject private var model: NotchModel
    @EnvironmentObject private var shelf: Shelf

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            RowHeader(title: "Shelf") {
                if !shelf.items.isEmpty { TextButton(text: "Clear") { shelf.clear() } }
            }
            HStack(spacing: 8) {
                airDropTile
                if shelf.items.isEmpty && shelf.copying == 0 { emptyTile } else { files }
            }
            .frame(height: FileTile.height)
        }
    }

    /// Always a drop target; also a button once there is something on the shelf to send.
    private var airDropTile: some View {
        Group {
            if shelf.items.isEmpty {
                airDropFace.help("Drop files here to AirDrop them")
            } else {
                Button { AirDrop.send(shelf.items.map(\.url)) } label: { airDropFace }
                    .buttonStyle(.plain)
                    .help("AirDrop everything on the shelf")
            }
        }
        .onGeometryChange(for: CGRect.self) { $0.frame(in: .global) } action: { model.airDropFrame = $0 }
        .animation(.easeOut(duration: 0.12), value: model.dropZone)
    }

    private var airDropFace: some View {
        let targeted = model.dropZone == .airDrop
        let tint = targeted ? Color.white : Color(red: 0.42, green: 0.71, blue: 1)
        return VStack(spacing: 4) {
            Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 17, weight: .medium))
                .symbolRenderingMode(.monochrome).foregroundStyle(tint)
            Text("AirDrop").font(.system(size: 10, weight: .medium)).foregroundStyle(tint)
        }
        .frame(width: 66, height: FileTile.height)
        .background(Color(red: 0.04, green: 0.45, blue: 1).opacity(targeted ? 1 : 0.2),
                    in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    private var emptyTile: some View {
        let targeted = model.dropZone == .shelf
        return RoundedRectangle(cornerRadius: 10, style: .continuous)
            .strokeBorder(.white.opacity(targeted ? 0.9 : 0.22), style: StrokeStyle(lineWidth: 1.2, dash: [4, 4]))
            .background(.white.opacity(targeted ? 0.12 : 0), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
            .overlay(Text(targeted ? "Let go to keep it here" : "Drop files here to keep them handy")
                .font(.system(size: 11)).foregroundStyle(.white.opacity(targeted ? 0.95 : 0.55)))
    }

    private var files: some View {
        TileStrip {
            if shelf.copying > 0 {
                ProgressView().controlSize(.small).frame(width: 48, height: FileTile.height)
            }
            ForEach(shelf.items) { item in
                FileTile(url: item.url, style: .named, isShelfItem: true, corner: .init(symbol: "xmark", label: "Remove from shelf") {
                    shelf.remove(item)
                }) { controller.close() }
            }
        }
        .background(.white.opacity(model.dropZone == .shelf ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }
}

// MARK: - Screenshots

private struct ScreenshotRow: View {
    unowned let controller: NotchController
    @EnvironmentObject private var screenshots: Screenshots
    @EnvironmentObject private var shelf: Shelf

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            RowHeader(title: "Screenshots") {
                TextButton(text: "Show Folder") {
                    NSWorkspace.shared.open(screenshots.folder)
                    controller.close()
                }
            }
            content.frame(height: FileTile.height)
        }
    }

    @ViewBuilder private var content: some View {
        if !screenshots.items.isEmpty {
            TileStrip {
                ForEach(screenshots.items) { shot in
                    FileTile(url: shot.url, style: .picture(isVideo: shot.isVideo), isShelfItem: false,
                             corner: .init(symbol: "doc.on.doc", label: "Copy", confirms: true) { Clipboard.copy(shot.url) },
                             keep: { shelf.add([shot.url]) }) { controller.close() }
                }
            }
        } else {
            HStack(spacing: 10) {
                switch screenshots.access {
                case .waiting: note("Waiting for permission to read \(screenshots.folder.lastPathComponent)")
                case .denied: PermissionButton(text: "Allow access to screenshots", pane: "Privacy_FilesAndFolders")
                case .missing: note("The screenshots folder doesn’t exist")
                case .ready: note("New screenshots will show up here")
                }
            }
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        }
    }

    private func note(_ text: String) -> some View {
        Text(text).font(.system(size: 11)).foregroundStyle(.white.opacity(0.55))
    }
}

// MARK: - Small parts

private struct RowHeader<Trailing: View>: View {
    let title: String
    @ViewBuilder let trailing: Trailing

    var body: some View {
        HStack {
            Text(title).font(.system(size: 11, weight: .semibold)).foregroundStyle(.white.opacity(0.65))
            Spacer()
            trailing
        }
        .frame(height: 14)
    }
}

/// Horizontal scroller whose right edge fades to hint at more.
private struct TileStrip<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView(.horizontal, showsIndicators: false) {
            HStack(spacing: 8) { content }.padding(.trailing, 20)
        }
        .mask(LinearGradient(stops: [.init(color: .black, location: 0.94), .init(color: .clear, location: 1)],
                             startPoint: .leading, endPoint: .trailing))
    }
}

struct IconButton: View {
    let symbol: String
    let label: String
    let size: CGFloat
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: size, weight: .semibold))
                .frame(width: size + 15, height: size + 11)
                .background(.white.opacity(hovering ? 0.14 : 0), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .foregroundStyle(.white)
        .onHover { hovering = $0 }
        .help(label)
        .accessibilityLabel(label)
    }
}

private struct TextButton: View {
    let text: String
    let action: () -> Void
    @State private var hovering = false

    var body: some View {
        Button(text, action: action)
            .buttonStyle(.plain)
            .font(.system(size: 11))
            .foregroundStyle(.white.opacity(hovering ? 1 : 0.55))
            .onHover { hovering = $0 }
    }
}

private struct PillButton: View {
    let text: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(text)
                .font(.system(size: 12, weight: .medium))
                .padding(.horizontal, 14).padding(.vertical, 7)
                .background(.white.opacity(0.14), in: Capsule())
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
    }
}

/// Opens the right page of System Settings after a permission was refused.
private struct PermissionButton: View {
    let text: String
    let pane: String

    var body: some View {
        PillButton(text: text) {
            if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?\(pane)") {
                NSWorkspace.shared.open(url)
            }
        }
    }
}
