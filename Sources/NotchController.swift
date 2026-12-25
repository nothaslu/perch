import AppKit
import Combine
import SwiftUI

/// What the views need to know about the notch itself.
final class NotchModel: ObservableObject {
    @Published var isOpen = false
    /// The cursor has rested on the notch long enough that it is about to open.
    @Published var isHinting = false
    @Published var notchSize = CGSize(width: 185, height: 32)
    @Published var showBesideNotch = UserDefaults.standard.bool(forKey: Prefs.showBesideNotch)

    /// Where a dragged file would land right now.
    enum DropZone { case shelf, airDrop }
    @Published var dropZone: DropZone?

    /// AirDrop tile frame in the panel's top-left coordinates, reported by the view.
    var airDropFrame: CGRect = .zero

    static let openBody = CGSize(width: 696, height: 220)
    /// The open panel plus room for its shadow.
    static let canvas = CGSize(width: openBody.width + 56, height: openBody.height + 28)
    static let wing: CGFloat = 34

    /// Seconds of hovering before the hint shows, and before the notch opens.
    static let hintDelay = 1.0
    static let openDelay = 2.0
    /// How far the hint swells past the notch, sideways and down.
    static let hintGrowth = CGSize(width: 7, height: 10)
}

/// Owns the panel that sits over the notch and decides when it opens and closes.
final class NotchController {
    let model = NotchModel()
    let spotify = SpotifyPlayer()
    let shelf = Shelf()
    let screenshots = Screenshots()
    private lazy var airDropInbox = AirDropInbox(shelf: shelf)

    private let panel = NotchPanel()
    private var subscriptions = Set<AnyCancellable>()
    private var eventMonitors: [Any] = []
    private var closeTimer: Timer?
    private var outsideSince: Date?
    private var hoverTimer: Timer?
    private var hoverStart = Date()
    private var frameWork: DispatchWorkItem?
    private var menuDepth = 0
    private var dragCountAtMouseDown = NSPasteboard(name: .drag).changeCount
    private let pinned = UserDefaults.standard.bool(forKey: Prefs.pinOpen)

    init() {
        let container = NotchContainerView(controller: self)
        let root = NotchRootView(controller: self)
            .environmentObject(model)
            .environmentObject(spotify)
            .environmentObject(shelf)
            .environmentObject(screenshots)
        container.install(NotchHostingView(rootView: AnyView(root)))
        panel.contentView = container

        // The strip beside the notch appears and disappears with playback.
        Publishers.CombineLatest3(spotify.$isPlaying, spotify.$track, model.$showBesideNotch)
            .receive(on: DispatchQueue.main)
            .sink { [weak self] _ in self?.syncFrame() }
            .store(in: &subscriptions)

        let center = NotificationCenter.default
        center.publisher(for: NSApplication.didChangeScreenParametersNotification)
            .sink { [weak self] _ in self?.screenChanged() }
            .store(in: &subscriptions)
        center.publisher(for: NSMenu.didBeginTrackingNotification)
            .sink { [weak self] _ in self?.menuDepth += 1 }
            .store(in: &subscriptions)
        center.publisher(for: NSMenu.didEndTrackingNotification)
            .sink { [weak self] _ in
                guard let self else { return }
                self.menuDepth = max(0, self.menuDepth - 1)
                self.outsideSince = nil
            }
            .store(in: &subscriptions)

        watchForFileDrags()
        screenChanged()
        panel.orderFrontRegardless()
        airDropInbox.start()
        screenshots.start()
        if pinned { open() }
    }

    // MARK: Geometry

    private var screen: NSScreen? {
        NSScreen.screens.first { $0.safeAreaInsets.top > 0 } ?? NSScreen.main ?? NSScreen.screens.first
    }

    private func screenChanged() {
        guard let screen else { return }
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            model.notchSize = CGSize(width: right.minX - left.maxX, height: screen.safeAreaInsets.top)
        } else {
            // No notch (lid closed on an external display): draw a stand-in as tall as the menu bar.
            let bar = screen.frame.maxY - screen.visibleFrame.maxY
            model.notchSize = CGSize(width: 185, height: max(24, bar))
        }
        syncFrame(animated: false)
    }

    var showsWings: Bool { model.showBesideNotch && spotify.isPlaying && spotify.track != nil }

    private func frame(width: CGFloat, height: CGFloat) -> NSRect {
        guard let screen else { return .zero }
        // Centre on the real notch; it is not always exactly mid-screen.
        var midX = screen.frame.midX
        if let left = screen.auxiliaryTopLeftArea, let right = screen.auxiliaryTopRightArea {
            midX = (left.maxX + right.minX) / 2
        }
        // Whole points, rounded outwards evenly so every size shares exactly the same centre.
        let left = (midX - width / 2).rounded(.down), right = (midX + width / 2).rounded(.up)
        return NSRect(x: left, y: screen.frame.maxY - height, width: right - left, height: height)
    }

    private var targetFrame: NSRect {
        if model.isOpen {
            return frame(width: NotchModel.canvas.width, height: NotchModel.canvas.height)
        }
        return closedFrame
    }

    private var closedFrame: NSRect {
        let wings = showsWings ? NotchModel.wing * 2 : 0
        let growth = model.isHinting ? NotchModel.hintGrowth : .zero
        return frame(width: model.notchSize.width + wings + (NotchShape.closedEar + growth.width) * 2,
                     height: model.notchSize.height + growth.height)
    }

    /// Grow the window before an animation needs the room and shrink it once the animation is over,
    /// so the closed panel never covers more of the menu bar than it draws.
    private func syncFrame(animated: Bool = true) {
        frameWork?.cancel()
        let target = targetFrame
        guard animated else { panel.setFrame(target, display: true); return }
        let grown = panel.frame.union(target)
        if grown != panel.frame { panel.setFrame(grown, display: true) }
        guard grown != target else { return }
        let work = DispatchWorkItem { [weak self] in
            guard let self else { return }
            self.panel.setFrame(self.targetFrame, display: true)
            // The cursor may have come back to the notch while the window was still large.
            if self.hoverArea.contains(NSEvent.mouseLocation) { self.hoverBegan() }
        }
        frameWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5, execute: work)
    }

    // MARK: Open and close

    /// The screen's top edge counts as inside, since that is where the cursor comes to rest.
    private var hoverArea: NSRect { closedFrame.insetBy(dx: 0, dy: -2) }

    /// Starts the countdown: hint after one second, open after two. Leaving the notch cancels it.
    func hoverBegan() {
        guard !model.isOpen, hoverTimer == nil else { return }
        hoverStart = Date()
        let timer = Timer(timeInterval: 0.03, repeats: true) { [weak self] _ in self?.hoverTick() }
        RunLoop.main.add(timer, forMode: .common)
        hoverTimer = timer
    }

    private func hoverTick() {
        guard hoverArea.contains(NSEvent.mouseLocation) else { return endHover() }
        guard menuDepth == 0 else { // right-click menu is up: start over once it closes
            hoverStart = Date()
            return setHinting(false)
        }
        let held = Date().timeIntervalSince(hoverStart)
        if held >= NotchModel.openDelay {
            open()
            NSHapticFeedbackManager.defaultPerformer.perform(.alignment, performanceTime: .now)
        } else if held >= NotchModel.hintDelay {
            setHinting(true)
        }
    }

    private func endHover() {
        hoverTimer?.invalidate()
        hoverTimer = nil
        setHinting(false)
    }

    private func setHinting(_ on: Bool) {
        guard model.isHinting != on else { return }
        model.isHinting = on
        syncFrame()
    }

    func open() {
        guard !model.isOpen else { return }
        hoverTimer?.invalidate()
        hoverTimer = nil
        model.isHinting = false
        model.isOpen = true
        outsideSince = nil
        syncFrame()
        spotify.refresh()
        shelf.dropMissing()
        screenshots.refresh()
        let timer = Timer(timeInterval: 0.1, repeats: true) { [weak self] _ in self?.closeIfMouseLeft() }
        RunLoop.main.add(timer, forMode: .common) // keeps running during drags
        closeTimer = timer
    }

    func close() {
        guard model.isOpen, !pinned else { return }
        closeTimer?.invalidate()
        closeTimer = nil
        model.isOpen = false
        model.dropZone = nil
        syncFrame()
    }

    private func closeIfMouseLeft() {
        guard menuDepth == 0 else { return }
        let area = frame(width: NotchModel.openBody.width, height: NotchModel.openBody.height).insetBy(dx: -10, dy: -10)
        if area.contains(NSEvent.mouseLocation) {
            outsideSince = nil
        } else if let since = outsideSince {
            if Date().timeIntervalSince(since) > 0.3 { close() }
        } else {
            outsideSince = Date()
        }
    }

    // MARK: Drops

    /// Open as soon as a dragged file gets near the notch, since the notch alone is a small target.
    private func watchForFileDrags() {
        let dragboard = NSPasteboard(name: .drag)
        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDown, handler: { [weak self] _ in
            self?.dragCountAtMouseDown = dragboard.changeCount
        }) { eventMonitors.append(monitor) }

        if let monitor = NSEvent.addGlobalMonitorForEvents(matching: .leftMouseDragged, handler: { [weak self] _ in
            guard let self, !self.model.isOpen, dragboard.changeCount != self.dragCountAtMouseDown else { return }
            let near = self.frame(width: self.model.notchSize.width + 260, height: self.model.notchSize.height + 90)
            guard near.contains(NSEvent.mouseLocation),
                  dragboard.availableType(from: DropIntake.types) != nil else { return }
            self.open()
        }) { eventMonitors.append(monitor) }
    }

    func dropZone(at point: CGPoint, isShelfItem: Bool) -> NotchModel.DropZone? {
        if model.isOpen, model.airDropFrame.insetBy(dx: -6, dy: -6).contains(point) { return .airDrop }
        return isShelfItem ? nil : .shelf
    }

    func receive(_ pasteboard: NSPasteboard, in zone: NotchModel.DropZone) -> Bool {
        DropIntake.receive(pasteboard, zone: zone, shelf: shelf)
    }

    // MARK: Menu

    func showMenu() {
        let menu = NSMenu()
        menu.addItem(ActionItem("Show Track Beside the Notch", checked: model.showBesideNotch) { [model] in
            model.showBesideNotch.toggle()
            UserDefaults.standard.set(model.showBesideNotch, forKey: Prefs.showBesideNotch)
        })
        menu.addItem(ActionItem("Open at Login", checked: LoginItem.isOn) { LoginItem.toggle() })
        menu.addItem(.separator())
        menu.addItem(ActionItem("Quit Perch") { NSApp.terminate(nil) })
        menu.popUp(positioning: nil, at: NSEvent.mouseLocation, in: nil)
    }
}

// MARK: - Window

final class NotchPanel: NSPanel {
    init() {
        super.init(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        isOpaque = false
        backgroundColor = .clear
        hasShadow = false
        isMovable = false
        hidesOnDeactivate = false
        isReleasedWhenClosed = false
        level = NSWindow.Level(rawValue: NSWindow.Level.mainMenu.rawValue + 3)
        collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary, .ignoresCycle]
        appearance = NSAppearance(named: .darkAqua)
    }

    override var canBecomeKey: Bool { true }
    override var canBecomeMain: Bool { false }

    // AppKit would otherwise push the window down below the menu bar.
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}

final class NotchHostingView: NSHostingView<AnyView> {
    override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
}

/// Handles hover, right-click and drops for the whole panel.
final class NotchContainerView: NSView {
    private unowned let controller: NotchController

    init(controller: NotchController) {
        self.controller = controller
        super.init(frame: .zero)
        registerForDraggedTypes(DropIntake.types)
        addTrackingArea(NSTrackingArea(rect: .zero,
                                       options: [.mouseEnteredAndExited, .activeAlways, .inVisibleRect],
                                       owner: self))
    }

    required init?(coder: NSCoder) { fatalError("not used") }

    override var isFlipped: Bool { true }

    func install(_ hosting: NotchHostingView) {
        hosting.sizingOptions = []
        hosting.safeAreaRegions = [] // the notch is where we want to draw
        hosting.autoresizingMask = []
        addSubview(hosting)
        pinHosting()
    }

    /// The interface always draws on a full-size canvas hung from the notch, and the window only reveals more or less of it.
    /// If it resized with the window, opening would animate from the wrong place and drift away from the screen edge.
    private func pinHosting() {
        let size = NotchModel.canvas
        subviews.first?.frame = NSRect(x: (bounds.width - size.width) / 2, y: 0, width: size.width, height: size.height)
    }

    override func resizeSubviews(withOldSize oldSize: NSSize) { pinHosting() }

    override func mouseEntered(with event: NSEvent) { controller.hoverBegan() }
    override func rightMouseDown(with event: NSEvent) { controller.showMenu() }

    // MARK: Drops

    private func update(_ sender: NSDraggingInfo) -> NSDragOperation {
        let source = sender.draggingSource as? DragSource
        let zone = controller.dropZone(at: convert(sender.draggingLocation, from: nil),
                                       isShelfItem: source?.isShelfItem ?? false)
        if controller.model.dropZone != zone { controller.model.dropZone = zone }
        return zone == nil ? [] : .copy
    }

    override func draggingEntered(_ sender: NSDraggingInfo) -> NSDragOperation {
        controller.open()
        return update(sender)
    }

    override func draggingUpdated(_ sender: NSDraggingInfo) -> NSDragOperation { update(sender) }
    override func draggingExited(_ sender: NSDraggingInfo?) { controller.model.dropZone = nil }
    override func draggingEnded(_ sender: NSDraggingInfo) { controller.model.dropZone = nil }

    override func performDragOperation(_ sender: NSDraggingInfo) -> Bool {
        guard let zone = controller.model.dropZone else { return false }
        return controller.receive(sender.draggingPasteboard, in: zone)
    }
}
