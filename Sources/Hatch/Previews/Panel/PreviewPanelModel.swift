import AppKit
import SwiftUI

/// A window as shown in the preview panel. A plain value so views (and the settings mock)
/// don't depend on live Accessibility elements.
struct PreviewEntry: Identifiable, Equatable {
    let id: CGWindowID
    var title: String
    var appName: String
    /// Window width / height.
    var aspect: CGFloat
    var isMinimized = false
    var isAppHidden = false
    var isOtherSpace = false
    var isFullscreen = false

    init(id: CGWindowID, title: String, appName: String, aspect: CGFloat,
         isMinimized: Bool = false, isAppHidden: Bool = false, isOtherSpace: Bool = false, isFullscreen: Bool = false) {
        self.id = id
        self.title = title
        self.appName = appName
        self.aspect = aspect
        self.isMinimized = isMinimized
        self.isAppHidden = isAppHidden
        self.isOtherSpace = isOtherSpace
        self.isFullscreen = isFullscreen
    }

    init(_ w: WindowInfo) {
        self.init(id: w.id, title: w.displayTitle, appName: w.appName,
                  aspect: w.frame.height > 0 ? w.frame.width / w.frame.height : 1.6,
                  isMinimized: w.isMinimized, isAppHidden: w.isAppHidden,
                  isOtherSpace: !w.isOnScreen && !w.isMinimized && !w.isAppHidden,
                  isFullscreen: w.isFullscreen)
    }

    /// True when ScreenCaptureKit can take a fresh picture of it.
    var isCapturable: Bool { !isMinimized && !isAppHidden && !isOtherSpace }
}

/// Parts of the panel the controller hit-tests itself (right/middle clicks, swipes, hover),
/// because SwiftUI hover/click handling is unreliable in a non-activating panel.
enum PreviewHitRegion: Hashable {
    case card(CGWindowID)
    case header
    case media
    case viewport
}

struct PreviewRegionsKey: PreferenceKey {
    static let defaultValue: [PreviewHitRegion: CGRect] = [:]
    static func reduce(value: inout [PreviewHitRegion: CGRect], nextValue: () -> [PreviewHitRegion: CGRect]) {
        value.merge(nextValue(), uniquingKeysWith: { _, new in new })
    }
}

/// Reports a view's frame (in the panel's root coordinate space) for controller hit-testing.
struct PreviewRegionReporter: View {
    let region: PreviewHitRegion
    var body: some View {
        GeometryReader { g in
            Color.clear.preference(key: PreviewRegionsKey.self,
                                   value: [region: g.frame(in: .named(PreviewMetrics.rootSpace))])
        }
    }
}

enum PreviewSwipeDirection: Equatable {
    case up, down, left, right
}

enum PreviewHeaderAction {
    case minimizeAll, restoreAll, closeAll, quit
}

/// Short visual "nudge" of a card after a swipe gesture fired.
struct PreviewNudge: Equatable {
    let id: CGWindowID
    let direction: PreviewSwipeDirection
    var offset: CGSize {
        switch direction {
        case .up: return CGSize(width: 0, height: -14)
        case .down: return CGSize(width: 0, height: 14)
        case .left: return CGSize(width: -14, height: 0)
        case .right: return CGSize(width: 14, height: 0)
        }
    }
}

/// Actions triggered from the preview UI. Implemented by `PreviewController`; nil in the
/// settings mock, where buttons do nothing.
@MainActor
protocol PreviewInteraction: AnyObject {
    func focus(_ id: CGWindowID)
    func close(_ id: CGWindowID)
    func toggleMinimize(_ id: CGWindowID)
    func zoom(_ id: CGWindowID)
    func shake(_ id: CGWindowID)
    func headerAction(_ action: PreviewHeaderAction)
    func openNewWindow()
    func activateApp()
    func pinMedia()
}

/// State rendered by the preview panel.
@MainActor
final class PreviewPanelModel: ObservableObject {
    enum Content: Equatable { case none, windows, folder }

    @Published var content: Content = .none
    @Published var appName = ""
    @Published var appIcon: NSImage?
    @Published var entries: [PreviewEntry] = []
    @Published var layout = PreviewLayoutResult()
    @Published var hoveredID: CGWindowID?
    @Published var nudge: PreviewNudge?
    @Published var media: MediaSession?
    @Published var folder: FolderPopModel?

    let thumbnails = PreviewThumbnailStore()
    weak var interaction: PreviewInteraction?

    /// Latest frames of hit-testable regions in root coordinates (top-left origin of the panel).
    var regions: [PreviewHitRegion: CGRect] = [:]

    func region(at point: CGPoint) -> PreviewHitRegion? {
        let viewport = regions[.viewport]
        for (region, rect) in regions {
            guard case .card = region, rect.contains(point) else { continue }
            if let viewport, !viewport.contains(point) { continue }
            return region
        }
        if let r = regions[.media], r.contains(point) { return .media }
        if let r = regions[.header], r.contains(point) { return .header }
        return nil
    }
}
