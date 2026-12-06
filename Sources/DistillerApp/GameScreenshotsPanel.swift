import AppKit
import Observation
import SwiftUI
import DistillerCore

/// Capture Screenshots, from the Submit window: a floating panel like the community check's
/// (above full-screen games, without taking focus) for capturing the game while it runs in the
/// player's own bottle with its checked recipe. The game is started if it isn't running; if
/// it is, the panel attaches to it. Add Screenshots adds the captures to the ones the Submit
/// window offers to share; the game keeps running.
@MainActor
@Observable
final class GameScreenshotsSession {
    let game: Game
    @ObservationIgnored private(set) var capturer: ScreenshotCapturer!
    private let model: AppModel
    private var panel: NSPanel?
    private static var open: GameScreenshotsSession?

    private init(game: Game, model: AppModel, room: Int) {
        self.game = game
        self.model = model
        // A launcher's game starts through the launcher (steam.exe): capture the game's own
        // program's window, not the launcher's.
        let path = game.launchedBy?.program ?? game.recipe.launch?.program ?? game.recipe.launch?.exe
        let program = path.map { ($0.replacingOccurrences(of: "\\", with: "/") as NSString).lastPathComponent }
        capturer = ScreenshotCapturer(
            limit: room,
            programName: { program },
            gameIsRunning: { [weak model] in model?.isPlaying(game) ?? false }
        )
    }

    /// Opens the panel for `game`, starting the game unless it's running already.
    static func show(for game: Game, model: AppModel) {
        if let open {
            open.capturer.hideOverlay()
            open.panel?.orderFrontRegardless()
            OverGame.shown()
            return
        }
        guard !ScreenshotCapturer.isOpen else {
            model.errorMessage = "A community check is capturing screenshots. Finish it first."
            return
        }
        let room = CommunityMedia.maxCaptures - (game.communityCheck?.captures?.count ?? 0)
        guard room > 0 else {
            model.errorMessage = "\(game.title) already has \(CommunityMedia.maxCaptures) screenshots, the most it keeps. Remove some in the Submit window (right-click one) to make room."
            return
        }
        let session = GameScreenshotsSession(game: game, model: model, room: room)
        open = session
        if !model.isPlaying(game) { model.launch(game) }
        session.present()
    }

    /// Swaps the panel for the compact overlay.
    func compact() {
        capturer.showOverlay(hiding: panel)
    }

    func finish(keeping: Bool) {
        capturer.stop()
        if keeping, !capturer.isEmpty {
            model.addCommunityCaptures(capturer.captures, automatic: capturer.automatic, to: game)
        }
        panel?.orderOut(nil)
        panel = nil
        Self.open = nil
    }

    private func present() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 260),
            styleMask: [.titled, .utilityWindow, .hudWindow, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panel.title = "Capture Screenshots"
        OverGame.place(panel)
        panel.becomesKeyOnlyIfNeeded = true
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.sharingType = .none
        let hosting = FittingHostingView(rootView: GameScreenshotsPanelView(session: self))
        panel.contentView = hosting
        hosting.fitWindow()
        if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: screen.maxX - panel.frame.width - 24, y: screen.maxY - 24))
        }
        panel.orderFrontRegardless()
        OverGame.shown()
        self.panel = panel
        capturer.start()
    }
}

private struct GameScreenshotsPanelView: View {
    let session: GameScreenshotsSession

    var body: some View {
        let capturer = session.capturer!
        VStack(alignment: .leading, spacing: 12) {
            Text(session.game.title).font(.headline)
            Text("Play until \(session.game.title) shows something worth sharing, and capture it with \(ScreenshotCapturer.hotKeyDescription) or Capture. If the game keeps \(ScreenshotCapturer.hotKeyDescription) for itself, use Capture in \(ScreenshotCapturer.captureDelay) s and switch back to the game, or run `distiller capture` in Terminal. Nothing personal (account names, chat) should be on screen.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            CaptureControls(capturer: capturer) { session.compact() }

            Divider()
            HStack {
                Button("Cancel") { session.finish(keeping: false) }
                    .help("Close without keeping these screenshots. The game keeps running.")
                Spacer()
                let count = capturer.captures.count + capturer.automatic.count
                Button(count == 0 ? "Done" : "Add \(count == 1 ? "Screenshot" : "\(count) Screenshots")") {
                    session.finish(keeping: true)
                }
                .buttonStyle(.borderedProminent)
                .help("Add them to the screenshots you can share in the Submit window. The game keeps running.")
            }
        }
        .padding(16)
        .frame(width: 380)
        .overlay {
            if capturer.flash {
                Color.white.opacity(0.25).allowsHitTesting(false)
            }
        }
    }
}
