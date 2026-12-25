import AppKit
import Combine

struct Screenshot: Identifiable, Equatable {
    let url: URL
    let date: Date
    var id: URL { url }
    var isVideo: Bool { url.pathExtension.lowercased() == "mov" }
}

/// The newest captures from wherever macOS is set to save screenshots.
final class Screenshots: ObservableObject {
    @Published private(set) var items: [Screenshot] = []
    @Published private(set) var access = FolderWatcher.Access.waiting
    @Published private(set) var folder = Screenshots.configuredFolder

    private static let limit = 24
    private static let extensions: Set<String> = ["png", "jpg", "jpeg", "heic", "tiff", "gif", "pdf", "mov"]

    private let queue = DispatchQueue(label: "perch.screenshots", qos: .userInitiated)
    private var watcher: FolderWatcher?

    /// The folder chosen in the Screenshot app's Options menu; the Desktop when none is.
    private static var configuredFolder: URL {
        let domain = "com.apple.screencapture" as CFString
        CFPreferencesAppSynchronize(domain)
        if let path = CFPreferencesCopyAppValue("location" as CFString, domain) as? String, !path.isEmpty {
            return URL(fileURLWithPath: (path as NSString).expandingTildeInPath, isDirectory: true)
        }
        return FileManager.default.urls(for: .desktopDirectory, in: .userDomainMask)[0]
    }

    func start() {
        let folder = self.folder
        watcher = FolderWatcher(folder: folder, queue: queue) { [weak self] access in
            let found = access == .ready ? Self.scan(folder) : []
            DispatchQueue.main.async {
                guard let self, self.folder == folder else { return }
                self.access = access
                if found != self.items { self.items = found }
            }
        }
        watcher?.start()
    }

    /// Called when the notch opens: follow a changed save location, and retry if access was missing.
    func refresh() {
        let current = Self.configuredFolder
        if current != folder {
            folder = current
            items = []
            access = .waiting
            start()
        } else if access == .denied || access == .missing {
            start()
        }
    }

    private static func scan(_ folder: URL) -> [Screenshot] {
        let keys: [URLResourceKey] = [.creationDateKey, .isRegularFileKey]
        let urls = (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: keys,
                                                                 options: .skipsHiddenFiles)) ?? []
        // A dedicated folder is taken as is; on the Desktop only real captures count.
        let shared = ["Desktop", "Documents", "Downloads"].contains(folder.lastPathComponent)
        return urls.compactMap { url -> Screenshot? in
            guard extensions.contains(url.pathExtension.lowercased()),
                  let values = try? url.resourceValues(forKeys: Set(keys)), values.isRegularFile == true,
                  !shared || isCapture(url) else { return nil }
            return Screenshot(url: url, date: values.creationDate ?? .distantPast)
        }
        .sorted { $0.date > $1.date }
        .prefix(limit).map { $0 }
    }

    private static func isCapture(_ url: URL) -> Bool {
        getxattr(url.path, "com.apple.metadata:kMDItemIsScreenCapture", nil, 0, 0, 0) > 0
    }
}
