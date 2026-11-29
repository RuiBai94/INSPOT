import Foundation

/// Resolves all on-disk paths for INSPOT's local library and app support data.
enum LibraryLocation {
    static let libraryPathKey = "libraryPath"

    /// Root directory of the active library bundle.
    static var rootURL: URL {
        if let envPath = ProcessInfo.processInfo.environment["INSPO_LIBRARY_PATH"],
           !envPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: (envPath as NSString).expandingTildeInPath, isDirectory: true)
        }
        if let stored = UserDefaults.standard.string(forKey: libraryPathKey),
           !stored.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: (stored as NSString).expandingTildeInPath, isDirectory: true)
        }
        let pictures = FileManager.default.urls(for: .picturesDirectory, in: .userDomainMask)[0]
        let inspotLib = pictures.appending(path: "INSPOT.library", directoryHint: .isDirectory)
        return inspotLib
    }

    /// SwiftData SQLite store inside the library folder.
    static var storeURL: URL {
        rootURL.appending(path: "library.store", directoryHint: .notDirectory)
    }

    /// Eagle-style per-item folders: Items/<UUID>/<filename>.<ext>
    static var itemsDirectory: URL {
        rootURL.appending(path: "Items", directoryHint: .isDirectory)
    }


    /// Disk-cached thumbnails scoped to this library.
    static var thumbnailsDirectory: URL {
        rootURL.appending(path: "Thumbnails", directoryHint: .isDirectory)
    }

    /// Per-user application support directory (extension, Agent Connect runtime, and local config).
    static var appSupportDirectory: URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        return base.appending(path: "INSPOT", directoryHint: .isDirectory)
    }

    static var binDirectory: URL {
        appSupportDirectory.appending(path: "bin", directoryHint: .isDirectory)
    }


    static var chromeExtensionDirectory: URL {
        appSupportDirectory.appending(path: "ChromeExtension", directoryHint: .isDirectory)
    }

    static var agentConnectDirectory: URL {
        appSupportDirectory.appending(path: "AgentConnect", directoryHint: .isDirectory)
    }

    static var agentCacheDirectory: URL {
        rootURL.appending(path: ".agent-cache", directoryHint: .isDirectory)
    }

    static var agentExportsDirectory: URL {
        appSupportDirectory.appending(path: "AgentExports", directoryHint: .isDirectory)
    }

    static var agentBinaryURL: URL {
        binDirectory.appending(path: "inspo-agent", directoryHint: .notDirectory)
    }

    static var agentConfigURL: URL {
        if let envPath = ProcessInfo.processInfo.environment["INSPO_AGENT_CONFIG"],
           !envPath.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty {
            return URL(fileURLWithPath: (envPath as NSString).expandingTildeInPath, isDirectory: false)
        }
        return appSupportDirectory.appending(path: "agent-connect.json", directoryHint: .notDirectory)
    }

    static var logsDirectory: URL {
        let base = FileManager.default.urls(for: .libraryDirectory, in: .userDomainMask)[0]
        return base.appending(path: "Logs/INSPOT", directoryHint: .isDirectory)
    }

    /// Creates all required library and app-support directories. Safe to call repeatedly.
    static func ensureDirectories() {
        let fm = FileManager.default
        let dirs = [
            rootURL,
            itemsDirectory,
            thumbnailsDirectory,
            appSupportDirectory,
            binDirectory
        ]
        for dir in dirs {
            try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        }
    }
}
