import Foundation

/// Seeds bundled ChromeExtension, AgentConnect docs/SKILL.md, and the native `inspo-agent` binary
/// from `INSPOT.app/Contents/Resources/` into Application Support on launch.
@MainActor
enum ResourceBootstrap {

    static func bootstrapAtLaunch() {
        seedBundledChromeExtensionIfNeeded()
        seedBundledAgentConnectIfNeeded()
    }

    static func seedBundledAgentConnectIfNeeded() {
        let fm = FileManager.default
        LibraryLocation.ensureDirectories()

        if let bundledAgent = Bundle.main.resourceURL?.appending(path: "bin/inspo-agent"),
           fm.fileExists(atPath: bundledAgent.path) {
            let dest = LibraryLocation.agentBinaryURL
            let shouldCopy: Bool = {
                guard fm.isExecutableFile(atPath: dest.path) else { return true }
                let srcDate = (try? fm.attributesOfItem(atPath: bundledAgent.path)[.modificationDate] as? Date) ?? .distantPast
                let dstDate = (try? fm.attributesOfItem(atPath: dest.path)[.modificationDate] as? Date) ?? .distantPast
                return srcDate > dstDate
            }()
            if shouldCopy {
                try? fm.removeItem(at: dest)
                if (try? fm.copyItem(at: bundledAgent, to: dest)) != nil {
                    try? fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: dest.path)
                    stripQuarantine(dest.path)
                }
            }
        }

        if let bundledDocs = Bundle.main.resourceURL?.appending(path: "AgentConnect"),
           fm.fileExists(atPath: bundledDocs.path) {
            let target = LibraryLocation.agentConnectDirectory
            try? fm.removeItem(at: target)
            try? fm.copyItem(at: bundledDocs, to: target)
        }
    }

    static func seedBundledChromeExtensionIfNeeded() {
        let fm = FileManager.default
        guard let bundled = Bundle.main.resourceURL?.appending(path: "ChromeExtension"),
              fm.fileExists(atPath: bundled.appending(path: "manifest.json").path) else {
            return
        }
        let target = LibraryLocation.chromeExtensionDirectory
        let shouldCopy: Bool = {
            let dstManifest = target.appending(path: "manifest.json")
            guard fm.fileExists(atPath: dstManifest.path) else { return true }
            let srcDate = (try? fm.attributesOfItem(atPath: bundled.appending(path: "manifest.json").path)[.modificationDate] as? Date) ?? .distantPast
            let dstDate = (try? fm.attributesOfItem(atPath: dstManifest.path)[.modificationDate] as? Date) ?? .distantPast
            return srcDate > dstDate
        }()
        if shouldCopy {
            LibraryLocation.ensureDirectories()
            try? fm.removeItem(at: target)
            try? fm.copyItem(at: bundled, to: target)
        }
    }

    private static func stripQuarantine(_ path: String) {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xattr")
        process.arguments = ["-d", "com.apple.quarantine", path]
        process.standardOutput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        try? process.run()
        process.waitUntilExit()
    }
}
