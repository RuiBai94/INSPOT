import Foundation
import SwiftData

/// The one model container. Opens an explicit store inside `LibraryLocation.storeURL`
/// so an unsandboxed app never collides with the shared `~/Library/Application Support/default.store`.
@MainActor
enum Store {
    static let container: ModelContainer = {
        LibraryLocation.ensureDirectories()
        let config = ModelConfiguration(url: LibraryLocation.storeURL)
        do {
            return try ModelContainer(
                for: ShelfCategory.self, Asset.self, SmartFolder.self, InspirationSite.self,
                configurations: config
            )
        } catch {
            fatalError("Could not open the library store at \(LibraryLocation.storeURL.path): \(error)")
        }
    }()
}
