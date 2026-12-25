import AppKit
import QuickLookThumbnailing

/// Calls back whenever a folder's contents change.
final class FolderWatcher {
    enum Access { case waiting, ready, denied, missing }

    let folder: URL
    private let queue: DispatchQueue
    private let onChange: (Access) -> Void // called on `queue`
    private var source: DispatchSourceFileSystemObject?
    private var pending: DispatchWorkItem?

    init(folder: URL, queue: DispatchQueue, onChange: @escaping (Access) -> Void) {
        self.folder = folder
        self.queue = queue
        self.onChange = onChange
    }

    deinit { source?.cancel() }

    func start() {
        queue.async { [weak self] in
            guard let self, self.source == nil else { return }
            // Listing first is what makes macOS ask for access; it waits here for the answer.
            do {
                _ = try FileManager.default.contentsOfDirectory(atPath: self.folder.path)
            } catch CocoaError.fileReadNoSuchFile {
                return self.onChange(.missing)
            } catch {
                return self.onChange(.denied)
            }
            let descriptor = open(self.folder.path, O_EVTONLY)
            guard descriptor >= 0 else { return self.onChange(.denied) }
            let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: descriptor, eventMask: .write, queue: self.queue)
            source.setEventHandler { [weak self] in self?.changed() }
            source.setCancelHandler { Darwin.close(descriptor) }
            source.resume()
            self.source = source
            self.onChange(.ready)
        }
    }

    private func changed() {
        pending?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.onChange(.ready) }
        pending = work
        queue.asyncAfter(deadline: .now() + 0.2, execute: work)
    }
}

enum AirDrop {
    private static var service: NSSharingService?

    static func send(_ urls: [URL]) {
        guard !urls.isEmpty else { return }
        // Next turn of the run loop, so a drag that led here can finish first.
        DispatchQueue.main.async {
            guard let service = NSSharingService(named: .sendViaAirDrop), service.canPerform(withItems: urls) else {
                NSSound.beep()
                return
            }
            self.service = service
            NSApp.activate()
            service.perform(withItems: urls)
        }
    }
}

enum Clipboard {
    /// Puts both the file and, for images, the picture on the clipboard, so it pastes into Finder and into chats.
    static func copy(_ url: URL) {
        let item = NSPasteboardItem()
        item.setString(url.absoluteString, forType: .fileURL)
        if url.pathExtension.lowercased() == "png", let data = try? Data(contentsOf: url) {
            item.setData(data, forType: .png)
        } else if let tiff = NSImage(contentsOf: url)?.tiffRepresentation {
            item.setData(tiff, forType: .tiff)
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.writeObjects([item])
    }
}

/// Turns whatever was dropped into files.
enum DropIntake {
    static let types: [NSPasteboard.PasteboardType] =
        [.fileURL] + NSFilePromiseReceiver.readableDraggedTypes.map { NSPasteboard.PasteboardType($0) } + [.png, .tiff]

    private static let queue = OperationQueue()

    static func receive(_ pasteboard: NSPasteboard, zone: NotchModel.DropZone, shelf: Shelf) -> Bool {
        // Ordinary files.
        let options: [NSPasteboard.ReadingOptionKey: Any] = [.urlReadingFileURLsOnly: true]
        if let urls = pasteboard.readObjects(forClasses: [NSURL.self], options: options) as? [URL], !urls.isEmpty {
            if zone == .airDrop { AirDrop.send(urls) } else { shelf.add(urls) }
            return true
        }

        // Files that only exist once we accept them (Photos, Mail, browsers).
        if let promises = pasteboard.readObjects(forClasses: [NSFilePromiseReceiver.self]) as? [NSFilePromiseReceiver], !promises.isEmpty {
            for promise in promises {
                guard let folder = shelf.makeFolder() else { continue }
                promise.receivePromisedFiles(atDestination: folder, options: [:], operationQueue: queue) { url, error in
                    guard error == nil else { return }
                    DispatchQueue.main.async {
                        shelf.adopt(url)
                        if zone == .airDrop { AirDrop.send([url]) }
                    }
                }
            }
            return true
        }

        // Bare image data.
        if let image = NSImage(pasteboard: pasteboard), let tiff = image.tiffRepresentation,
           let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]),
           let folder = shelf.makeFolder() {
            let stamp = DateFormatter()
            stamp.dateFormat = "yyyy-MM-dd 'at' HH.mm.ss"
            let url = folder.appendingPathComponent("Image \(stamp.string(from: Date())).png")
            guard (try? png.write(to: url)) != nil else { return false }
            shelf.adopt(url)
            if zone == .airDrop { AirDrop.send([url]) }
            return true
        }
        return false
    }
}

final class Thumbnails {
    static let shared = Thumbnails()
    private let cache = NSCache<NSString, NSImage>()

    private init() { cache.countLimit = 120 }

    func load(_ url: URL, side: CGFloat) async -> NSImage {
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]))?.contentModificationDate
        let key = "\(url.path)|\(side)|\(modified?.timeIntervalSince1970 ?? 0)" as NSString
        if let hit = cache.object(forKey: key) { return hit }

        let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: side, height: side), scale: 2,
                                                   representationTypes: .thumbnail)
        if let preview = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request) {
            cache.setObject(preview.nsImage, forKey: key)
            return preview.nsImage
        }
        return NSWorkspace.shared.icon(forFile: url.path)
    }
}
