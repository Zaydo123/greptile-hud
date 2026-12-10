import AppKit
import Combine
import SwiftUI

/// Entry point for the Previews feature module (Dock window previews, Folder Pop, media
/// controls). Called once from AppDelegate after launch.
@MainActor
enum PreviewsModule {
    /// Strong reference: `Services.previews` is weak.
    private static var controller: PreviewController?
    private static var cancellables: Set<AnyCancellable> = []
    private static var panesRegistered = false

    static func start() {
        registerPanes()
        let controller = Self.controller ?? PreviewController()
        Self.controller = controller
        controller.start()
        Services.previews = controller

        MediaPinnedPlayer.shared.restore()
        cancellables.removeAll()
        PreviewStores.media.$value
            .map(\.lyricsEnabled).removeDuplicates().dropFirst()
            .sink { _ in DispatchQueue.main.async { MediaPinnedPlayer.shared.settingsChanged() } }
            .store(in: &cancellables)
    }

    static func stop() {
        controller?.stop()
        if Services.previews === controller { Services.previews = nil }
        MediaPinnedPlayer.shared.stop()
        cancellables.removeAll()
    }

    private static func registerPanes() {
        guard !panesRegistered else { return }
        panesRegistered = true
        SettingsRegistry.register(SettingsPane(id: "dock-previews", title: "Dock Previews", symbol: "rectangle.on.rectangle",
                                               color: .blue, section: .features, order: 10,
                                               keywords: ["preview", "thumbnail", "hover", "dock", "window", "layout", "compact",
                                                          "embedded", "title", "traffic lights", "swipe", "shake", "expand", "size"]) {
            AnyView(PreviewSettingsPane())
        })
        SettingsRegistry.register(SettingsPane(id: "folder-pop", title: "Folder Pop", symbol: "folder.fill",
                                               color: .cyan, section: .features, order: 11,
                                               keywords: ["folder", "stack", "files", "downloads", "finder", "sort", "hidden"]) {
            AnyView(FolderPopSettingsPane())
        })
        SettingsRegistry.register(SettingsPane(id: "media-controls", title: "Media Controls", symbol: "play.circle.fill",
                                               color: .pink, section: .features, order: 12,
                                               keywords: ["music", "spotify", "now playing", "lyrics", "volume", "pin", "player"]) {
            AnyView(MediaSettingsPane())
        })
    }
}
