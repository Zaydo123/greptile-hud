import AppKit
import EventKit
import QuartzCore
import SwiftUI

// GreptileHUD supports macOS 13, while Hatch was written against macOS 14. These shims use the
// macOS 14 API when available and degrade gracefully (no animation / no arrow keys) on 13.

private struct OnChangeWithOld<V: Equatable>: ViewModifier {
    let value: V
    let action: (V, V) -> Void
    @State private var last: V?

    func body(content: Content) -> some View {
        content
            .onAppear { last = value }
            .onChange(of: value) { new in
                let old = last ?? new
                last = new
                action(old, new)
            }
    }
}

extension View {
    /// `onChange(of:)` with the (old, new) signature on every supported macOS.
    @ViewBuilder
    func compatOnChange<V: Equatable>(of value: V, _ action: @escaping (V, V) -> Void) -> some View {
        if #available(macOS 14.0, *) {
            onChange(of: value) { old, new in action(old, new) }
        } else {
            modifier(OnChangeWithOld(value: value, action: action))
        }
    }

    /// Up/down arrow handling for search fields; on macOS 13 the arrows simply aren't bound.
    @ViewBuilder
    func compatArrowKeys(up: @escaping () -> Void, down: @escaping () -> Void) -> some View {
        if #available(macOS 14.0, *) {
            onKeyPress(.upArrow) { up(); return .handled }
                .onKeyPress(.downArrow) { down(); return .handled }
        } else {
            self
        }
    }

    @ViewBuilder
    func compatBounce<V: Equatable>(value: V) -> some View {
        if #available(macOS 14.0, *) { symbolEffect(.bounce, value: value) } else { self }
    }

    @ViewBuilder
    func compatVariableColor(isActive: Bool) -> some View {
        if #available(macOS 14.0, *) { symbolEffect(.variableColor.iterative, isActive: isActive) } else { self }
    }

    @ViewBuilder
    func compatSymbolReplace() -> some View {
        if #available(macOS 14.0, *) { contentTransition(.symbolEffect(.replace)) } else { self }
    }
}

extension EKEventStore {
    func compatRequestAccess(to type: EKEntityType, completion: @escaping (Bool, Error?) -> Void) {
        if #available(macOS 14.0, *) {
            if type == .event { requestFullAccessToEvents(completion: completion) }
            else { requestFullAccessToReminders(completion: completion) }
        } else {
            requestAccess(to: type, completion: completion)
        }
    }
}

/// Per-frame callback: the view's CADisplayLink on macOS 14+, a 60 Hz timer on macOS 13.
/// The callback returns whether it needs another frame; when it doesn't, the ticker pauses
/// until `isPaused = false`.
final class FrameTicker: NSObject {
    private let callback: (CFTimeInterval) -> Bool
    private var displayLink: AnyObject?
    private var timer: Timer?

    var isPaused = false {
        didSet {
            if #available(macOS 14.0, *) { (displayLink as? CADisplayLink)?.isPaused = isPaused }
        }
    }

    init(view: NSView, callback: @escaping (CFTimeInterval) -> Bool) {
        self.callback = callback
        super.init()
        if #available(macOS 14.0, *) {
            let l = view.displayLink(target: self, selector: #selector(linkFired(_:)))
            l.add(to: .main, forMode: .common)
            displayLink = l
        } else {
            let t = Timer(timeInterval: 1.0 / 60.0, repeats: true) { [weak self] _ in self?.fire(CACurrentMediaTime()) }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }

    @available(macOS 14.0, *)
    @objc private func linkFired(_ link: CADisplayLink) { fire(link.timestamp) }

    private func fire(_ now: CFTimeInterval) {
        guard !isPaused else { return }
        if !callback(now) { isPaused = true }
    }

    func invalidate() {
        if #available(macOS 14.0, *) { (displayLink as? CADisplayLink)?.invalidate() }
        displayLink = nil
        timer?.invalidate()
        timer = nil
    }
}
