//
//  TabNavigator.swift
//  boringNotch
//
//  Tab switching with direction-aware transitions:
//  - click on a tab icon: the new tab drops in from the top (like opening Home)
//  - two-finger swipe left/right: the new tab slides in from that side
//

import AppKit
import Combine
import Defaults
import SwiftUI

enum TabSwitchKind {
    case click
    case swipeForward   // fingers right → next tab, slides in from the left
    case swipeBackward  // fingers left → previous tab, slides in from the right
}

@MainActor
final class TabNavigator: ObservableObject {
    static let shared = TabNavigator()

    @Published private(set) var lastKind: TabSwitchKind = .click

    private init() {}

    /// Tabs currently shown in the tab bar, in order.
    var visibleTabs: [NotchViews] {
        tabs.map(\.view).filter { $0 != .shelf || Defaults[.boringShelf] }
    }

    func select(_ view: NotchViews, kind: TabSwitchKind = .click) {
        let coordinator = BoringViewCoordinator.shared
        guard coordinator.currentView != view else { return }
        // Update the transition first so the outgoing view re-renders with it,
        // then switch on the next runloop turn.
        lastKind = kind
        DispatchQueue.main.async {
            withAnimation(.spring(response: 0.42, dampingFraction: 0.85)) {
                coordinator.currentView = view
            }
        }
    }

    func step(_ offset: Int) {
        let list = visibleTabs
        guard let index = list.firstIndex(of: BoringViewCoordinator.shared.currentView) else { return }
        let target = index + offset
        guard list.indices.contains(target) else { return }
        select(list[target], kind: offset > 0 ? .swipeForward : .swipeBackward)
    }

    var transition: AnyTransition {
        switch lastKind {
        case .click:
            return .asymmetric(
                insertion: .scale(scale: 0.8, anchor: .top).combined(with: .opacity),
                removal: .opacity
            )
        // Content follows the fingers: a swipe to the right pushes the old tab
        // out to the right and brings the new one in from the left.
        case .swipeForward:
            return .asymmetric(
                insertion: .move(edge: .leading).combined(with: .opacity),
                removal: .move(edge: .trailing).combined(with: .opacity)
            )
        case .swipeBackward:
            return .asymmetric(
                insertion: .move(edge: .trailing).combined(with: .opacity),
                removal: .move(edge: .leading).combined(with: .opacity)
            )
        }
    }
}

// MARK: - Horizontal two-finger swipe

extension View {
    /// Calls `onSwipe(+1)` for a swipe to the next tab and `onSwipe(-1)` for the previous one.
    /// One call per gesture.
    func horizontalSwipe(onSwipe: @escaping (Int) -> Void) -> some View {
        background(HorizontalSwipeMonitor(onSwipe: onSwipe))
    }
}

private struct HorizontalSwipeMonitor: NSViewRepresentable {
    let onSwipe: (Int) -> Void

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        context.coordinator.install(on: view)
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        context.coordinator.onSwipe = onSwipe
    }

    static func dismantleNSView(_ nsView: NSView, coordinator: Coordinator) {
        coordinator.remove()
    }

    func makeCoordinator() -> Coordinator { Coordinator(onSwipe: onSwipe) }

    @MainActor final class Coordinator: NSObject {
        var onSwipe: (Int) -> Void
        private var monitor: Any?
        private var accumulated: CGFloat = 0
        private var fired = false
        private let threshold: CGFloat = 50

        init(onSwipe: @escaping (Int) -> Void) {
            self.onSwipe = onSwipe
        }

        func install(on view: NSView) {
            remove()
            monitor = NSEvent.addLocalMonitorForEvents(matching: [.scrollWheel]) { [weak self, weak view] event in
                guard let self, let window = view?.window, event.window === window else { return event }
                self.handle(event)
                return event
            }
        }

        func remove() {
            if let monitor { NSEvent.removeMonitor(monitor) }
            monitor = nil
        }

        private func handle(_ event: NSEvent) {
            // Only real trackpad gestures, ignore momentum after lift-off.
            guard event.hasPreciseScrollingDeltas, event.momentumPhase == [] else { return }

            if event.phase == .began {
                accumulated = 0
                fired = false
            }
            if event.phase == .ended || event.phase == .cancelled {
                accumulated = 0
                fired = false
                return
            }

            let dx = event.scrollingDeltaX
            let dy = event.scrollingDeltaY
            guard abs(dx) > abs(dy) * 1.5, !fired else { return }

            // Direction of the fingers, whatever the "natural scrolling" setting.
            let fingerDX = event.isDirectionInvertedFromDevice ? dx : -dx
            accumulated += fingerDX
            if abs(accumulated) >= threshold {
                fired = true
                // Fingers right → next tab, fingers left → previous (Max's preference).
                onSwipe(accumulated > 0 ? 1 : -1)
            }
        }
    }
}
