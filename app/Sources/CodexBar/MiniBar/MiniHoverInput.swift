import AppKit
import KeyboardShortcuts

struct MiniSwipe {
    enum Input {
        case wheel
        case trackpad(inverted: Bool)
    }

    enum Action: Equatable {
        case vertical(Int)
        case navigate(Int)
    }

    private var distance = CGPoint.zero
    private var fired = false
    private var last: TimeInterval = -.infinity

    var horizontalOffset: CGFloat {
        guard !self.fired else { return 0 }
        return max(-6, min(6, self.distance.x * 0.45))
    }

    mutating func step(
        movement: CGPoint,
        input: Input,
        phase: NSEvent.Phase,
        momentum: Bool,
        time: TimeInterval) -> Action?
    {
        guard !momentum else { return nil }
        let elapsed = time - self.last
        self.last = time
        guard case let .trackpad(inverted) = input else {
            let delta = abs(movement.x) > abs(movement.y) ? movement.x : -movement.y
            guard delta != 0, elapsed > 0.12 else { return nil }
            return .navigate(delta > 0 ? 1 : -1)
        }
        if phase.contains(.began) || (phase.isEmpty && elapsed > 0.28) {
            self.distance = .zero
            self.fired = false
        }
        if phase.contains(.ended) || phase.contains(.cancelled) {
            self.distance = .zero
            self.fired = true
            return nil
        }
        guard !self.fired, !phase.contains(.mayBegin) else { return nil }

        // Normalize to physical finger motion regardless of the Natural scrolling preference.
        let sign: CGFloat = inverted ? 1 : -1
        self.distance.x += movement.x * sign
        self.distance.y -= movement.y * sign
        let horizontal = abs(self.distance.x)
        let vertical = abs(self.distance.y)
        guard vertical > horizontal ? vertical >= 9 : horizontal >= 14 else { return nil }
        // Wait for a dominant axis so a diagonal start cannot trigger the wrong kind of switch.
        guard max(horizontal, vertical) >= 1.2 * min(horizontal, vertical) else { return nil }
        self.fired = true
        if vertical > horizontal { return .vertical(self.distance.y > 0 ? 1 : -1) }
        return .navigate(self.distance.x > 0 ? 1 : -1)
    }
}

enum MiniHoverRegion {
    static func inMenuBar(_ pointer: CGPoint, screen: CGRect, height: CGFloat) -> Bool {
        guard !screen.isEmpty, height > 0, height < screen.height else { return false }
        return pointer.x >= screen.minX && pointer.x <= screen.maxX &&
            pointer.y > screen.maxY - height && pointer.y <= screen.maxY
    }

    @MainActor
    static func overMenuBar(_ pointer: CGPoint, retaining: Bool = false) -> Bool {
        let screens = NSScreen.screens
        for screen in screens {
            let frame = screen.frame
            guard pointer.x >= frame.minX, pointer.x <= frame.maxX, pointer.y <= frame.maxY else { continue }
            let thickness = max(NSStatusBar.system.thickness, screen.safeAreaInsets.top)
            guard pointer.y > frame.maxY - thickness - 5 else { continue }
            guard screen == screens.first || NSScreen.screensHaveSeparateSpaces else { continue }
            // An auto-hidden bar can be revealed without shrinking the visible frame.
            let reserved = frame.maxY - screen.visibleFrame.maxY
            let height = reserved > 0 ? min(reserved, thickness + 5) : thickness
            // Visibility may change without the pointer moving. Only require it to start a swipe.
            let band = retaining ? max(height, thickness) + 1 : height
            if self.inMenuBar(pointer, screen: frame, height: band),
               retaining || NSMenu.menuBarVisible() { return true }
        }
        return false
    }

    static func contains(_ pointer: CGPoint, button: CGRect, screenTop: CGFloat?) -> Bool {
        guard !button.isEmpty, pointer.x >= button.minX, pointer.x < button.maxX,
              pointer.y >= button.minY else { return false }
        // The pointer can rest exactly on the upper screen edge, outside CGRect.contains.
        if pointer.y <= button.maxY { return true }
        guard let screenTop, screenTop - button.maxY <= 5 else { return false }
        return pointer.y <= screenTop
    }
}

/// A transient menu bar layout or visibility change is not a pointer exit.
struct MiniBarExit {
    private var lastInside: CGPoint?
    private var outsideSince: TimeInterval?

    mutating func confirmed(at point: CGPoint, inside: Bool, now: TimeInterval) -> Bool {
        if inside || self.lastInside == point {
            self.lastInside = point
            self.outsideSince = nil
            return false
        }
        guard let start = self.outsideSince else {
            self.outsideSince = now
            return false
        }
        return now - start >= 0.18
    }
}

/// Hovering the icon and swiping anywhere on the bar are separate reasons to hold rotation.
struct MiniRotationHold: Equatable {
    private(set) var onButton = false
    private(set) var swiped = false

    var isHolding: Bool {
        self.onButton || self.swiped
    }

    func updated(onButton: Bool, inMenuBar: Bool, swipe: Bool = false) -> Self {
        Self(onButton: onButton, swiped: (self.swiped || swipe) && (onButton || inMenuBar))
    }

    func allowsRotation(paused: Bool, menuOpen: Bool) -> Bool {
        !self.isHolding && !paused && !menuOpen
    }
}

@MainActor
final class MiniHoverInput: NSResponder {
    private weak var button: NSStatusBarButton?
    private weak var controller: MiniBarController?
    private var tracking: NSTrackingArea?
    private var localMonitor: Any?
    private var globalMonitor: Any?
    #if DEBUG
    private var localCount = 0
    private var globalCount = 0
    private var enteredCount = 0
    private var barSwitches = 0
    #endif
    private var watch: Task<Void, Never>?
    private var swipe = MiniSwipe()
    private var beganOutside = false
    private let nextKey = KeyboardShortcuts.Name("miniHoverNext", initial: .init(.a))
    private var hold = MiniRotationHold()
    private var exitTracker = MiniBarExit()

    func attach(to button: NSStatusBarButton, controller: MiniBarController) {
        self.button = button
        self.controller = controller
        let area = NSTrackingArea(
            rect: .zero,
            options: [.activeAlways, .inVisibleRect, .mouseEnteredAndExited, .mouseMoved],
            owner: self,
            userInfo: nil)
        button.addTrackingArea(area)
        self.tracking = area
        // Menu bar scrolls can arrive via another process or without a local event window.
        // Observe precise swipes across the bar. Only consume local events over our own button.
        self.localMonitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            self?.receive(event, global: false) == true ? nil : event
        }
        self.globalMonitor = NSEvent.addGlobalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            _ = self?.receive(event, global: true)
        }
    }

    private func receive(_ event: NSEvent, global: Bool) -> Bool {
        let onButton = self.inside
        guard event.momentumPhase.isEmpty else { return onButton }
        let accepted = self.controller?.canHover == true &&
            (onButton || (event.hasPreciseScrollingDeltas && MiniHoverRegion.overMenuBar(NSEvent.mouseLocation)))
        if event.phase.contains(.began) { self.beganOutside = !accepted }
        if event.phase.isEmpty || event.phase.contains(.ended) || event.phase.contains(.cancelled) {
            self.beganOutside = false
        }
        guard accepted, !self.beganOutside else { return false }
        #if DEBUG
        if global { self.globalCount += 1 } else { self.localCount += 1 }
        #endif
        let input: MiniSwipe.Input = event.hasPreciseScrollingDeltas
            ? .trackpad(inverted: event.isDirectionInvertedFromDevice) : .wheel
        let action = self.swipe.step(
            movement: CGPoint(x: event.scrollingDeltaX, y: event.scrollingDeltaY),
            input: input,
            phase: event.phase,
            momentum: !event.momentumPhase.isEmpty,
            time: event.timestamp)
        // Establish the hold before selection restarts the rotation timer.
        let didSwipe = event.hasPreciseScrollingDeltas && action != nil
        if didSwipe {
            _ = self.exitTracker.confirmed(
                at: NSEvent.mouseLocation,
                inside: true,
                now: ProcessInfo.processInfo.systemUptime)
        }
        self.apply(self.hold.updated(onButton: onButton, inMenuBar: true, swipe: didSwipe))
        if let controller = self.controller {
            let motion = MiniStripMotion.state(for: controller)
            if event.hasPreciseScrollingDeltas,
               !event.phase.contains(.ended),
               !event.phase.contains(.cancelled),
               action == nil
            {
                let offset = self.swipe.horizontalOffset
                if offset != 0 || motion.isDragging {
                    motion.updateDrag(offset)
                }
            } else if motion.isDragging {
                motion.endDrag()
            }
        }
        switch action {
        case let .vertical(direction):
            #if DEBUG
            if !onButton { self.barSwitches += 1 }
            #endif
            self.controller?.step(direction, verticalSwipe: true)
        case let .navigate(direction): self.controller?.step(direction)
        case nil: break
        }
        return onButton
    }

    private var inside: Bool {
        guard let button, let window = button.window, !button.isHiddenOrHasHiddenAncestor,
              self.controller?.canHover == true else { return false }
        let pointer = NSEvent.mouseLocation
        let frame = window.convertToScreen(button.convert(button.bounds, to: nil))
        return MiniHoverRegion.contains(pointer, button: frame, screenTop: window.screen?.frame.maxY)
    }

    #if DEBUG
    /// Opt-in counts only. No coordinates, scroll deltas or account identifiers.
    var diagnosticCounts: [String: Int] {
        [
            "local": self.localCount,
            "global": self.globalCount,
            "entered": self.enteredCount,
            "barSwipes": self.barSwitches,
            "swipeHold": self.hold.swiped ? 1 : 0,
            "barVisible": NSMenu.menuBarVisible() ? 1 : 0,
            "monitor": self.globalMonitor == nil ? 0 : 1,
            "visible": self.button?.window?.isVisible == true ? 1 : 0,
            "hidden": self.button?.isHiddenOrHasHiddenAncestor == true ? 1 : 0,
        ]
    }
    #endif

    override func mouseEntered(with event: NSEvent) { self.updatePointer() }
    override func mouseMoved(with event: NSEvent) { self.updatePointer() }
    override func mouseExited(with event: NSEvent) { self.updatePointer() }

    private func updatePointer() {
        let onButton = self.inside
        let point = NSEvent.mouseLocation
        let exited = self.hold.swiped && self.exitTracker.confirmed(
            at: point,
            inside: onButton || MiniHoverRegion.overMenuBar(point, retaining: true),
            now: ProcessInfo.processInfo.systemUptime)
        self.apply(self.hold.updated(onButton: onButton, inMenuBar: !exited))
    }

    private func apply(_ next: MiniRotationHold) {
        guard next != self.hold else { return }
        let wasOnButton = self.hold.onButton
        if !next.swiped { self.exitTracker = MiniBarExit() }
        self.hold = next
        if let controller = self.controller {
            MiniStripMotion.state(for: controller).isHolding = next.isHolding
        }
        self.controller?.setHover(next)
        if next.onButton != wasOnButton {
            if next.onButton {
                self.registerShortcut()
            } else {
                KeyboardShortcuts.removeHandler(for: self.nextKey)
            }
        }
        guard next.isHolding else {
            self.watch?.cancel()
            self.watch = nil
            return
        }
        guard self.watch == nil else { return }
        // A status item only receives exit events for its own button. Follow the pointer
        // until it leaves the whole menu bar, without installing a global mouse-move monitor.
        self.watch = Task { [weak self] in
            while !Task.isCancelled {
                do { try await Task.sleep(for: .milliseconds(100)) } catch { return }
                guard let self else { return }
                self.updatePointer()
            }
        }
    }

    private func registerShortcut() {
        #if DEBUG
        self.enteredCount += 1
        #endif
        KeyboardShortcuts.onKeyDown(for: self.nextKey) { [weak self] in
            guard let self, self.hold.onButton else { return }
            guard self.inside else { self.updatePointer(); return }
            self.controller?.step(1)
        }
    }

    func suspendButton() {
        self.apply(self.hold.updated(onButton: false, inMenuBar: self.hold.swiped))
    }

    func detach() {
        if let controller = self.controller {
            let motion = MiniStripMotion.state(for: controller)
            motion.isHolding = false
            motion.endDrag()
        }
        self.apply(MiniRotationHold())
        if let localMonitor { NSEvent.removeMonitor(localMonitor) }
        if let globalMonitor { NSEvent.removeMonitor(globalMonitor) }
        if let tracking { self.button?.removeTrackingArea(tracking) }
        self.tracking = nil
        self.localMonitor = nil
        self.globalMonitor = nil
        self.controller = nil
    }
}
