import AppKit
import SwiftUI

enum TraySwipeAction: Equatable { case archive, trash }
/// Locks direction early so a diagonal vertical scroll cannot delete a capture.
struct TraySwipeTracker {
    enum Axis { case undecided, horizontal, vertical }
    private(set) var x: CGFloat = 0
    private(set) var y: CGFloat = 0
    private(set) var axis: Axis = .undecided
    mutating func change(dx: CGFloat, dy: CGFloat) -> Bool {
        x += dx; y += dy
        if axis == .undecided {
            if abs(x) > 12 && abs(x) > abs(y) * 1.5 { axis = .horizontal }
            else if abs(y) > 12 { axis = .vertical }
        }
        return axis == .horizontal
    }
    func result(cancelled: Bool) -> TraySwipeAction? {
        guard !cancelled, axis == .horizontal, abs(x) >= 50 else { return nil }
        return x < 0 ? .archive : .trash
    }
}

/// One router owns each gesture. Other cards cannot consume its events or momentum.
final class TraySwipeRouter {
    static let shared = TraySwipeRouter()
    private let sensors = NSHashTable<TraySwipeSensor>.weakObjects()
    private weak var owner: TraySwipeSensor?
    private var monitor: Any?
    func register(_ sensor: TraySwipeSensor) {
        sensors.add(sensor)
        guard monitor == nil else { return }
        monitor = NSEvent.addLocalMonitorForEvents(matching: .scrollWheel) { [weak self] event in
            guard let self else { return event }
            return self.route(event)
        }
    }
    func unregister(_ sensor: TraySwipeSensor) {
        sensors.remove(sensor)
        if owner === sensor { owner = nil }
    }
    static func hideDelta(_ delta: CGFloat, precise: Bool, inverted: Bool) -> CGFloat {
        precise ? (inverted ? -delta : delta) : delta * 24
    }
    private func route(_ event: NSEvent) -> NSEvent? {
        if event.phase.contains(.began) || event.phase.contains(.mayBegin) {
            owner?.reset(); owner = nil
        }
        if event.momentumPhase.isEmpty, owner?.tracking != true,
           !event.phase.contains(.ended), !event.phase.contains(.cancelled),
           event.scrollingDeltaX != 0 || event.scrollingDeltaY != 0 {
            let hits = sensors.allObjects.filter { sensor in
                guard sensor.window === event.window, !sensor.isHiddenOrHasHiddenAncestor else { return false }
                let point = sensor.convert(event.locationInWindow, from: nil)
                return sensor.bounds.intersection(sensor.visibleRect).contains(point)
            }
            owner = hits.first(where: { $0.horizontalActions }) ?? hits.first
        }
        guard let owner, owner.window === event.window else { return event }
        let dx = event.isDirectionInvertedFromDevice ? event.scrollingDeltaX : -event.scrollingDeltaX
        let dy = Self.hideDelta(event.scrollingDeltaY, precise: event.hasPreciseScrollingDeltas,
                                inverted: event.isDirectionInvertedFromDevice)
        let consumed = owner.receive(dx: dx, dy: dy,
            phase: event.phase, momentum: event.momentumPhase,
            point: owner.convert(event.locationInWindow, from: nil), wheel: !event.hasPreciseScrollingDeltas)
        // Balance the scroll view's begin/end even after claiming horizontal movement.
        if event.phase.contains(.ended) || event.phase.contains(.cancelled) { return event }
        return consumed ? nil : event
    }
}

/// The background view supplies geometry without stealing click or file drag events.
final class TraySwipeSensor: NSView {
    var progress: (CGFloat) -> Void = { _ in }
    var commit: (TraySwipeAction) -> Void = { _ in }
    var collapse: (() -> Void)?
    var advance: (() -> Void)? = nil
    var horizontalActions = true
    private var downwardAtStart: (() -> Void)?
    private var collapseDistance: CGFloat = 60
    private var tracker = TraySwipeTracker()
    private(set) var tracking = false
    private var consumeMomentum = false
    private var endTimer: Timer?
    override func hitTest(_ point: NSPoint) -> NSView? { nil }
    override func viewDidMoveToWindow() {
        super.viewDidMoveToWindow()
        reset()
        if window != nil { TraySwipeRouter.shared.register(self) }
        else { TraySwipeRouter.shared.unregister(self) }
    }
    deinit { endTimer?.invalidate() }
    func reset() {
        endTimer?.invalidate(); endTimer = nil
        tracking = false; consumeMomentum = false
        tracker = TraySwipeTracker()
    }
    // Kept separate from NSEvent routing so the full gesture lifecycle can be tested.
    @discardableResult
    func receive(dx: CGFloat, dy: CGFloat, phase: NSEvent.Phase,
                 momentum: NSEvent.Phase, point: NSPoint, wheel: Bool = false) -> Bool {
        if !momentum.isEmpty {
            let consume = consumeMomentum
            if momentum.contains(.ended) { consumeMomentum = false }
            return consume
        }
        if phase.contains(.began) {
            endTimer?.invalidate()
            tracking = false
            consumeMomentum = false
            tracker = TraySwipeTracker()
        }
        if !tracking {
            // mayBegin may have no useful location/deltas. Start on the first actual
            // movement, even when AppKit did not deliver began to this window.
            guard !phase.contains(.ended), !phase.contains(.cancelled),
                  dx != 0 || dy != 0,
                  bounds.intersection(visibleRect).contains(point) else { return false }
            tracker = TraySwipeTracker()
            tracking = true
            downwardAtStart = collapse
            collapseDistance = wheel || !horizontalActions ? 24 : 60
            consumeMomentum = false
        }
        let horizontal = tracker.change(dx: dx, dy: dy)
        let collapsing = downwardAtStart != nil && tracker.axis == .vertical && tracker.y < -12
        if horizontal && horizontalActions { progress(max(-110, min(110, tracker.x))) }
        if phase.contains(.ended) || phase.contains(.cancelled) {
            finish(cancelled: phase.contains(.cancelled))
        } else if phase.isEmpty {
            // Some mouse/driver scroll streams have no gesture phases.
            endTimer?.invalidate()
            endTimer = Timer.scheduledTimer(withTimeInterval: 0.18, repeats: false) { [weak self] _ in
                self?.finish(cancelled: false)
            }
        }
        return (horizontal && horizontalActions) || collapsing || (advance != nil && tracker.axis == .vertical && tracker.y > 12)
    }
    private func finish(cancelled: Bool) {
        guard tracking else { return }
        endTimer?.invalidate(); endTimer = nil
        let action = horizontalActions ? tracker.result(cancelled: cancelled) : nil
        let shouldCollapse = !cancelled && downwardAtStart != nil && tracker.axis == .vertical && tracker.y <= -collapseDistance
        let shouldAdvance = !cancelled && advance != nil && tracker.axis == .vertical && tracker.y >= collapseDistance
        consumeMomentum = shouldAdvance || (horizontalActions && tracker.axis == .horizontal) || shouldCollapse
        tracking = false
        progress(0)
        if shouldAdvance, let advance { DispatchQueue.main.async { advance() } }
        if shouldCollapse, let action = downwardAtStart { DispatchQueue.main.async { action() } }
        downwardAtStart = nil
        if let action {
            let callback = commit
            DispatchQueue.main.async { callback(action) }
        }
    }

}
struct TraySwipeCapture: NSViewRepresentable {
    var progress: (CGFloat) -> Void
    var commit: (TraySwipeAction) -> Void
    var collapse: (() -> Void)? = nil
    var advance: (() -> Void)? = nil
    var horizontalActions = true
    func makeNSView(context: Context) -> TraySwipeSensor {
        let view = TraySwipeSensor(); view.progress = progress; view.commit = commit; view.collapse = collapse; view.advance = advance; view.horizontalActions = horizontalActions; return view
    }
    func updateNSView(_ view: TraySwipeSensor, context: Context) { view.progress = progress; view.commit = commit; view.collapse = collapse; view.advance = advance; view.horizontalActions = horizontalActions }
}
