import AppKit
import Combine

struct ShelfItem: Identifiable, Codable, Equatable {
    let id: UUID
    let path: String
    /// True when the shelf holds its own copy; false when it only points at a file (received AirDrops in Downloads).
    let isCopy: Bool
    /// Where a copy came from.
    var original: String?

    var url: URL { URL(fileURLWithPath: path) }
    var name: String { url.lastPathComponent }
}

/// Temporary holding area. Dropped files are copied in (an instant, no-space clone on the same disk),
/// so they stay available even if the original moves.
final class Shelf: ObservableObject {
    @Published private(set) var items: [ShelfItem] = [] { didSet { save() } }
    @Published private(set) var copying = 0

    private let root: URL
    private let index: URL
    private let queue = DispatchQueue(label: "perch.shelf", qos: .userInitiated)
    private let files = FileManager.default

    init() {
        let support = files.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("Perch")
        root = support.appendingPathComponent("Shelf")
        index = support.appendingPathComponent("shelf.json")
        try? files.createDirectory(at: root, withIntermediateDirectories: true)
        if let data = try? Data(contentsOf: index), let saved = try? JSONDecoder().decode([ShelfItem].self, from: data) {
            items = saved.filter { files.fileExists(atPath: $0.path) }
        }
    }

    private func save() {
        try? JSONEncoder().encode(items).write(to: index, options: .atomic)
    }

    // MARK: Adding

    func add(_ urls: [URL]) {
        for url in urls where !url.path.hasPrefix(root.path) {
            copying += 1
            queue.async { [self] in
                var item: ShelfItem?
                if let folder = makeFolder() {
                    let copy = folder.appendingPathComponent(url.lastPathComponent)
                    if (try? files.copyItem(at: url, to: copy)) != nil {
                        item = ShelfItem(id: UUID(), path: copy.path, isCopy: true, original: url.path)
                    } else {
                        try? files.removeItem(at: folder)
                    }
                }
                DispatchQueue.main.async {
                    self.copying -= 1
                    if let item { self.items.insert(item, at: 0) } else { NSSound.beep() }
                }
            }
        }
    }

    /// Takes over a file that was written straight into a shelf folder.
    func adopt(_ url: URL) {
        items.insert(ShelfItem(id: UUID(), path: url.path, isCopy: true, original: nil), at: 0)
    }

    /// Shows a file without copying it.
    func reference(_ url: URL) {
        guard !items.contains(where: { $0.path == url.path }) else { return }
        items.insert(ShelfItem(id: UUID(), path: url.path, isCopy: false, original: nil), at: 0)
    }

    func makeFolder() -> URL? {
        let folder = root.appendingPathComponent(UUID().uuidString)
        return (try? files.createDirectory(at: folder, withIntermediateDirectories: true)) == nil ? nil : folder
    }

    // MARK: Removing

    func remove(_ item: ShelfItem) {
        items.removeAll { $0.id == item.id }
        discard(item)
    }

    func clear() {
        let old = items
        items = []
        old.forEach(discard)
    }

    func dropMissing() {
        let present = items.filter { files.fileExists(atPath: $0.path) }
        if present.count != items.count { items = present }
    }

    /// Referenced files are left alone. A copy is deleted only when its original is still there unchanged;
    /// otherwise it may be the last one, so it goes to the Trash.
    private func discard(_ item: ShelfItem) {
        guard item.isCopy, item.path.hasPrefix(root.path + "/") else { return }
        queue.async { [files] in
            if let original = item.original, Self.isSameFile(item.path, original) {
                try? files.removeItem(at: item.url)
            } else {
                try? files.trashItem(at: item.url, resultingItemURL: nil)
            }
            let folder = item.url.deletingLastPathComponent()
            if let left = try? files.contentsOfDirectory(atPath: folder.path), left.allSatisfy({ $0 == ".DS_Store" }) {
                try? files.removeItem(at: folder)
            }
        }
    }

    private static func isSameFile(_ copy: String, _ original: String) -> Bool {
        guard let a = try? FileManager.default.attributesOfItem(atPath: copy),
              let b = try? FileManager.default.attributesOfItem(atPath: original),
              a[.type] as? FileAttributeType == .typeRegular, b[.type] as? FileAttributeType == .typeRegular,
              let sizeA = a[.size] as? NSNumber, let sizeB = b[.size] as? NSNumber,
              let dateA = a[.modificationDate] as? Date, let dateB = b[.modificationDate] as? Date else { return false }
        return sizeA == sizeB && abs(dateA.timeIntervalSince(dateB)) < 1
    }
}

/// Puts files that arrive by AirDrop on the shelf. They stay in Downloads; the shelf points at them.
final class AirDropInbox {
    private let shelf: Shelf
    private let queue = DispatchQueue(label: "perch.airdrop")
    private var watcher: FolderWatcher?
    private var seenUntil = Date()

    init(shelf: Shelf) { self.shelf = shelf }

    func start() {
        guard let downloads = FileManager.default.urls(for: .downloadsDirectory, in: .userDomainMask).first else { return }
        watcher = FolderWatcher(folder: downloads, queue: queue) { [weak self] access in
            if access == .ready { self?.scan(downloads) }
        }
        watcher?.start()
    }

    private func scan(_ folder: URL) {
        let keys: Set<URLResourceKey> = [.addedToDirectoryDateKey, .quarantinePropertiesKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys),
                                                                 options: .skipsHiddenFiles)) ?? []
        var newest = seenUntil
        for url in urls {
            guard let values = try? url.resourceValues(forKeys: keys),
                  let added = values.addedToDirectoryDate, added > seenUntil else { continue }
            newest = max(newest, added)
            // AirDrop's background service tags what it saves with its own name.
            let agent = values.quarantineProperties?[kLSQuarantineAgentNameKey as String] as? String
            guard agent == "sharingd" || agent == "AirDrop" else { continue }
            DispatchQueue.main.async { self.shelf.reference(url) }
        }
        seenUntil = newest
    }
}
