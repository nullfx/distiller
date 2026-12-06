import AppKit
import SwiftUI
import DistillerCore

/// The capture panels' compact form, for playing full screen on one display: a small pill
/// above the game (like a game overlay) with a capture button, that shows more while the
/// pointer is over it (or when pinned open) and can be dragged anywhere; where it was is
/// remembered. Clicking it doesn't take focus from the game, and it's never in a screenshot
/// (only the game's own window is captured, and the overlay is excluded from screen sharing).
@MainActor
final class CaptureOverlay {
    private let panel: NSPanel

    init(capturer: ScreenshotCapturer, expand: @escaping () -> Void) {
        panel = NonKeyPanel(
            contentRect: NSRect(x: 0, y: 0, width: 60, height: 48),
            styleMask: [.borderless, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        OverGame.place(panel)
        panel.becomesKeyOnlyIfNeeded = true
        panel.isMovableByWindowBackground = true
        panel.backgroundColor = .clear
        panel.isOpaque = false
        panel.hasShadow = true
        panel.sharingType = .none
        let hosting = FittingHostingView(rootView: CaptureOverlayView(capturer: capturer, expand: expand))
        panel.contentView = hosting
        hosting.fitWindow()
        if !panel.setFrameUsingName(Self.frameName), let screen = NSScreen.main?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: screen.maxX - 220, y: screen.maxY - 24))
        }
        panel.setFrameAutosaveName(Self.frameName)
    }

    private static let frameName = "DistillerCaptureOverlay"

    func show() {
        panel.orderFrontRegardless()
        OverGame.shown()
    }
    func close() { panel.orderOut(nil) }
}

private struct CaptureOverlayView: View {
    @Bindable var capturer: ScreenshotCapturer
    let expand: () -> Void
    @State private var hovering = false
    @AppStorage("CaptureOverlayPinned") private var pinned = false

    var body: some View {
        let open = hovering || pinned
        HStack(spacing: 8) {
            Image(systemName: "line.3.horizontal")
                .font(.caption)
                .foregroundStyle(.white.opacity(0.6))
                .frame(width: 18, height: 34)
                .contentShape(Rectangle())
                // The handle itself starts the drag (a SwiftUI view on top would take the click).
                .overlay(WindowDragArea())
                .help("Drag to move")
            // During a timed capture the button shows the countdown and cancels it.
            Button { capturer.countdown == nil ? capturer.capture() : capturer.cancelCountdown() } label: {
                ZStack {
                    Circle().fill(capturer.countdown == nil ? Color.accentColor : Color.red)
                    if capturer.isCapturing {
                        ProgressView().controlSize(.small)
                    } else if let countdown = capturer.countdown {
                        // A stop square, with the seconds left: click to stop it.
                        VStack(spacing: 1) {
                            Image(systemName: "stop.fill").font(.system(size: 11, weight: .bold))
                            Text("\(countdown)").font(.system(size: 9, weight: .semibold).monospacedDigit())
                        }
                        .foregroundStyle(.white)
                    } else {
                        Image(systemName: "camera.fill").foregroundStyle(.white)
                    }
                }
                .frame(width: 34, height: 34)
            }
            .buttonStyle(.plain)
            .disabled(capturer.countdown == nil && !capturer.canCapture)
            .help(capturer.countdown == nil ? "Capture the game's window" : "Cancel the timed capture")
            if !open {
                Button { pinned = true } label: { Image(systemName: "chevron.right") }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white.opacity(0.7))
                    .help("Show more")
            }
            if open {
                if capturer.countdown != nil {
                    Button { capturer.cancelCountdown() } label: {
                        Label("Cancel", systemImage: "xmark.circle")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white)
                    .help("Stop the timed capture; nothing is taken")
                } else {
                    Button { capturer.capture(after: ScreenshotCapturer.captureDelay) } label: {
                        Label("\(ScreenshotCapturer.captureDelay) s", systemImage: "timer")
                    }
                    .buttonStyle(.plain)
                    .foregroundStyle(.white)
                    .disabled(!capturer.canCapture)
                    .help("Capture in \(ScreenshotCapturer.captureDelay) seconds")
                }
                if let last = capturer.thumbnails.last {
                    Image(nsImage: last)
                        .resizable()
                        .aspectRatio(16 / 9, contentMode: .fill)
                        .frame(width: 48, height: 27)
                        .clipShape(RoundedRectangle(cornerRadius: 3))
                }
                Text("\(capturer.captures.count + capturer.automatic.count)")
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.white.opacity(0.8))
                    .help("Screenshots taken")
                Button { pinned.toggle() } label: {
                    Image(systemName: pinned ? "pin.fill" : "pin")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.8))
                .help(pinned ? "Show only the capture button unless the pointer is over it" : "Keep it open")
                Button(action: expand) {
                    Image(systemName: "arrow.up.left.and.arrow.down.right")
                }
                .buttonStyle(.plain)
                .foregroundStyle(.white.opacity(0.8))
                .help("Show the full panel")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 7)
        .background(WindowDragArea())
        .background(Capsule().fill(.black.opacity(0.72)))
        .overlay {
            if capturer.flash { Capsule().fill(.white.opacity(0.35)).allowsHitTesting(false) }
        }
        .padding(4)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: open)
    }
}

/// Dragging here moves the window (the overlay has no title bar).
private struct WindowDragArea: NSViewRepresentable {
    final class DragView: NSView {
        // The game is the active app, so the first click on the overlay has to count.
        override func acceptsFirstMouse(for event: NSEvent?) -> Bool { true }
        override var mouseDownCanMoveWindow: Bool { true }
        override func mouseDown(with event: NSEvent) { window?.performDrag(with: event) }
    }
    func makeNSView(context: Context) -> DragView { DragView() }
    func updateNSView(_ view: DragView, context: Context) {}
}
