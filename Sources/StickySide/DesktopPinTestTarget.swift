import AppKit
import SwiftUI

private struct DesktopPinTestTargetsKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var showDesktopPinTestTargets: Bool {
        get { self[DesktopPinTestTargetsKey.self] }
        set { self[DesktopPinTestTargetsKey.self] = newValue }
    }
}

extension View {
    func desktopPinTestTarget(_ label: String, help: String? = nil) -> some View {
        background {
            DesktopPinTestTargetMarker(label: label, help: help)
        }
    }
}

private struct DesktopPinTestTargetMarker: View {
    @Environment(\.showDesktopPinTestTargets) private var isActive
    @Environment(\.isEnabled) private var isEnabled
    let label: String
    let help: String?

    var body: some View {
        if isActive {
            DesktopPinTestTarget(label: label, help: help, isEnabled: isEnabled)
                .allowsHitTesting(false)
                .accessibilityHidden(true)
        }
    }
}

// SwiftUI buttons have no NSButton to inspect. This opt-in marker locates the
// rendered control so the self-test can send mouse events to its actual frame.
struct DesktopPinTestTarget: NSViewRepresentable {
    let label: String
    let help: String?
    let isEnabled: Bool

    final class Marker: NSView {
        var label = ""
        var help: String?
        var isEnabled = true

        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        func click() -> Bool {
            guard let window, window.isVisible, !bounds.isEmpty else { return false }
            let point = convert(NSPoint(x: bounds.midX, y: bounds.midY), to: nil)
            for type in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
                guard let event = NSEvent.mouseEvent(
                    with: type, location: point, modifierFlags: [],
                    timestamp: ProcessInfo.processInfo.systemUptime,
                    windowNumber: window.windowNumber, context: nil,
                    eventNumber: 0, clickCount: 1, pressure: 1
                ) else { return false }
                window.sendEvent(event)
            }
            return true
        }
    }

    func makeNSView(context: Context) -> Marker { Marker() }

    func updateNSView(_ view: Marker, context: Context) {
        view.label = label
        view.help = help
        view.isEnabled = isEnabled
    }

    static func find(_ label: String, in root: NSView?) -> [Marker] {
        guard let root else { return [] }
        if let target = root as? Marker, target.label == label, !target.bounds.isEmpty {
            return [target]
        }
        return root.subviews.flatMap { find(label, in: $0) }
    }
}
