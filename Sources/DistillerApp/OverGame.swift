import AppKit

/// Distiller's floating panels that sit over a running game (capture, community check,
/// performance): above full-screen games, on every Space, and kept in front.
///
/// Wine's Mac driver raises full-screen game windows above the menu bar, and a game that
/// changes the display mode captures the display, which puts a shield over everything below
/// `CGShieldingWindowLevel`. So the panels go just above that, and are brought to the front
/// again every second or so, since games re-order their own windows as they run.
///
/// macOS shows no window of a regular (Dock) app on another app's full-screen Space, whatever
/// its level; an accessory app's panels that join all Spaces do appear there. So while one of
/// these panels is shown, Distiller is an accessory app (its Dock icon and menu bar step
/// aside), and it's a regular app again once they're all closed.
@MainActor
enum OverGame {
    static let level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()) + 1)

    private final class Weak { weak var panel: NSPanel?; init(_ panel: NSPanel) { self.panel = panel } }
    private static var panels: [Weak] = []
    private static var timer: Timer?

    /// Puts `panel` over games and keeps it there while it's shown.
    static func place(_ panel: NSPanel) {
        // isFloatingPanel sets the level to .floating (3), below a full-screen game (Wine puts
        // those at 27): set it first, then the level.
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary, .ignoresCycle]
        panel.level = level
        panels.removeAll { $0.panel == nil || $0.panel === panel }
        panels.append(Weak(panel))
        updateActivationPolicy()
        guard timer == nil else { return }
        timer = Timer.scheduledTimer(withTimeInterval: 1.5, repeats: true) { _ in
            MainActor.assumeIsolated { keepInFront() }
        }
    }

    private static func keepInFront() {
        panels.removeAll { $0.panel == nil }
        for entry in panels {
            guard let panel = entry.panel, panel.isVisible, !panel.isMiniaturized else { continue }
            if panel.level != level { panel.level = level }
            panel.orderFrontRegardless()
        }
        updateActivationPolicy()
        if panels.isEmpty {
            timer?.invalidate()
            timer = nil
        }
    }

    /// Accessory while a panel is shown (so it can appear over a full-screen game's Space),
    /// regular otherwise.
    private static func updateActivationPolicy() {
        let showing = panels.contains { $0.panel?.isVisible == true }
        let wanted: NSApplication.ActivationPolicy = showing ? .accessory : .regular
        guard NSApp.activationPolicy() != wanted else { return }
        NSApp.setActivationPolicy(wanted)
    }

    /// Call after showing a panel placed here, so it can appear over a full-screen game at once.
    static func shown() {
        updateActivationPolicy()
    }
}

/// A panel that never takes keyboard focus: clicking it leaves the game focused (games running
/// full screen minimize when they lose it).
final class NonKeyPanel: NSPanel {
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }
}
