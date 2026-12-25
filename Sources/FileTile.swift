import AppKit
import SwiftUI

/// One file: click to open, drag to use it anywhere, right-click for more.
struct FileTile: View {
    enum Style { case named, picture(isVideo: Bool) }

    /// The small button that appears in the tile's corner on hover.
    struct Corner {
        let symbol: String
        let label: String
        var confirms = false
        let action: () -> Void
    }

    static let height: CGFloat = 57

    let url: URL
    let style: Style
    let isShelfItem: Bool
    let corner: Corner
    var keep: (() -> Void)?
    let onOpen: () -> Void

    @State private var image: NSImage?
    @State private var hovering = false
    @State private var confirmed = false

    var body: some View {
        face
            .overlay(DragSurface(url: url, image: image, isShelfItem: isShelfItem, onClick: openFile, menu: menu) { hovering = $0 })
            .overlay(alignment: .topTrailing) {
                if hovering || confirmed { cornerButton }
            }
            .help(url.lastPathComponent)
            .task(id: url) { image = await Thumbnails.shared.load(url, side: 140) }
    }

    @ViewBuilder private var face: some View {
        switch style {
        case .named:
            VStack(spacing: 3) {
                Group {
                    if let image { Image(nsImage: image).resizable().scaledToFit() } else { Color.clear }
                }
                .frame(width: 52, height: 34)
                .clipShape(RoundedRectangle(cornerRadius: 3, style: .continuous))
                Text(url.lastPathComponent)
                    .font(.system(size: 10)).lineLimit(1).truncationMode(.middle)
                    .foregroundStyle(.white.opacity(0.8))
                    .frame(width: 60)
            }
            .frame(width: 68, height: Self.height)
            .background(.white.opacity(hovering ? 0.18 : 0.09), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
        case .picture(let isVideo):
            Color.white.opacity(0.09)
                .frame(width: 88, height: Self.height)
                .overlay { if let image { Image(nsImage: image).resizable().scaledToFill() } }
                .overlay {
                    if isVideo {
                        Image(systemName: "play.fill").font(.system(size: 13))
                            .padding(7).background(.black.opacity(0.55), in: Circle())
                    }
                }
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(.white.opacity(hovering ? 0.7 : 0.14), lineWidth: 1))
        }
    }

    private var cornerButton: some View {
        Button {
            corner.action()
            guard corner.confirms else { return }
            confirmed = true
            DispatchQueue.main.asyncAfter(deadline: .now() + 1) { confirmed = false }
        } label: {
            Image(systemName: confirmed ? "checkmark" : corner.symbol)
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(.white)
                .frame(width: 20, height: 20)
                .background(.black.opacity(0.75), in: Circle())
                .overlay(Circle().strokeBorder(.white.opacity(0.3), lineWidth: 0.5))
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .padding(3)
        .help(corner.label)
        .accessibilityLabel(corner.label)
    }

    private func openFile() {
        NSWorkspace.shared.open(url)
        onOpen()
    }

    private func menu() -> NSMenu {
        let menu = NSMenu()
        menu.addItem(ActionItem("Open", openFile))
        menu.addItem(ActionItem("Copy") { Clipboard.copy(url) })
        menu.addItem(ActionItem("AirDrop…") { AirDrop.send([url]) })
        menu.addItem(ActionItem("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([url]) })
        menu.addItem(.separator())
        if let keep { menu.addItem(ActionItem("Keep on Shelf", keep)) }
        if isShelfItem { menu.addItem(ActionItem(corner.label, corner.action)) }
        return menu
    }
}

/// Drag source shared by all tiles, so a drag survives its tile disappearing when the notch closes.
final class DragSource: NSObject, NSDraggingSource {
    static let shelf = DragSource(isShelfItem: true)
    static let screenshots = DragSource(isShelfItem: false)

    let isShelfItem: Bool
    private init(isShelfItem: Bool) { self.isShelfItem = isShelfItem }

    // Copy only: dragging out never moves the file away.
    func draggingSession(_ session: NSDraggingSession, sourceOperationMaskFor context: NSDraggingContext) -> NSDragOperation { .copy }
}

/// Invisible layer over a tile that handles the mouse with AppKit, which gives real file drags.
private struct DragSurface: NSViewRepresentable {
    let url: URL
    let image: NSImage?
    let isShelfItem: Bool
    let onClick: () -> Void
    let menu: () -> NSMenu
    let onHover: (Bool) -> Void

    func makeNSView(context: Context) -> Surface { Surface() }

    func updateNSView(_ view: Surface, context: Context) {
        view.config = self
        view.setAccessibilityLabel(url.lastPathComponent)
    }

    final class Surface: NSView {
        var config: DragSurface?
        private var pressed: NSEvent?

        override init(frame: NSRect) {
            super.init(frame: frame)
            addTrackingArea(NSTrackingArea(rect: .zero, options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect], owner: self))
            setAccessibilityElement(true)
            setAccessibilityRole(.button)
        }

        required init?(coder: NSCoder) { fatalError("not used") }

        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override func mouseEntered(with event: NSEvent) { config?.onHover(true) }
        override func mouseExited(with event: NSEvent) { config?.onHover(false) }
        override func mouseDown(with event: NSEvent) { pressed = event }

        override func mouseUp(with event: NSEvent) {
            if pressed != nil { config?.onClick() }
            pressed = nil
        }

        override func mouseDragged(with event: NSEvent) {
            guard let start = pressed, let config,
                  hypot(event.locationInWindow.x - start.locationInWindow.x,
                        event.locationInWindow.y - start.locationInWindow.y) > 4 else { return }
            pressed = nil
            let item = NSDraggingItem(pasteboardWriter: config.url as NSURL)
            let picture = config.image ?? NSWorkspace.shared.icon(forFile: config.url.path)
            let scale = min(bounds.width / max(picture.size.width, 1), bounds.height / max(picture.size.height, 1))
            let size = NSSize(width: picture.size.width * scale, height: picture.size.height * scale)
            item.setDraggingFrame(NSRect(x: bounds.midX - size.width / 2, y: bounds.midY - size.height / 2,
                                         width: size.width, height: size.height), contents: picture)
            beginDraggingSession(with: [item], event: start, source: config.isShelfItem ? DragSource.shelf : DragSource.screenshots)
        }

        override func rightMouseDown(with event: NSEvent) {
            config?.menu().popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
        }

        override func accessibilityPerformPress() -> Bool { config?.onClick(); return true }
    }
}
