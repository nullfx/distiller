import AppKit
import Observation
import SwiftUI
import DistillerCore

/// The community check's panel: from the moment the installer starts, a small floating panel
/// (above full-screen games too, without taking focus from them) follows the test bottle. It
/// shows whether the installer is still running and which programs are running, so the
/// player can say which one is the game (many installers start a launcher or the game
/// themselves) or start an installed one. Screenshots can be captured at any point
/// (`ScreenshotCapturer`). Everything keeps running until the player answers; they choose
/// which captures to share (up to three) when they submit. Automatic ones are shared by
/// default only when the player captured none.
@MainActor
@Observable
final class CommunityCheckCaptureSession {
    let check: CommunityCheckSession
    /// What's running in the test bottle (Wine's own programs left out), refreshed every few seconds.
    private(set) var running: [ProgramInBottle] = []
    private(set) var installerIsRunning = true
    private(set) var installed: (programs: [ProgramInBottle], suggested: ProgramInBottle?) = ([], nil)
    /// The game's program, chosen by the player (or suggested when it's running).
    var gameProgram: ProgramInBottle?
    @ObservationIgnored private(set) var capturer: ScreenshotCapturer!

    private var panel: NSPanel?
    private var refresh: Task<Void, Never>?
    private var continuation: CheckedContinuation<CommunityCheckOutcome, Never>?

    private init(check: CommunityCheckSession) {
        self.check = check
        capturer = ScreenshotCapturer(
            programName: { [weak self] in self?.gameProgram?.program.name },
            gameIsRunning: { [weak self] in
                guard let self, let program = self.gameProgram else { return false }
                return self.running.contains(program)
            }
        )
    }

    /// Shows the panel and waits for the player's answer.
    static func run(check: CommunityCheckSession) async -> CommunityCheckOutcome {
        let session = CommunityCheckCaptureSession(check: check)
        return await withCheckedContinuation { continuation in
            session.continuation = continuation
            session.show()
        }
    }

    /// Starts an installed program and makes it the game's program.
    func start(_ program: ProgramInBottle) {
        do {
            try check.start(program)
            gameProgram = program
            startProblem = nil
        } catch {
            NSSound.beep()
            startProblem = error.localizedDescription
        }
    }
    private(set) var startProblem: String?

    func finish(_ outcome: CommunityCheckOutcome) {
        refresh?.cancel()
        refresh = nil
        capturer.stop()
        panel?.orderOut(nil)
        panel = nil
        continuation?.resume(returning: outcome)
        continuation = nil
    }

    /// Swaps the panel for the compact overlay.
    func compact() {
        capturer.showOverlay(hiding: panel)
    }

    func works() {
        guard let gameProgram else { return }
        finish(.works(program: gameProgram, screenshots: capturer.captures, automatic: capturer.automatic))
    }

    private func show() {
        let panel = NSPanel(
            contentRect: NSRect(x: 0, y: 0, width: 380, height: 320),
            styleMask: [.titled, .utilityWindow, .hudWindow, .nonactivatingPanel],
            backing: .buffered, defer: false
        )
        panel.title = "Community Check"
        panel.level = .statusBar
        panel.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary]
        panel.isFloatingPanel = true
        panel.hidesOnDeactivate = false
        panel.becomesKeyOnlyIfNeeded = true
        panel.standardWindowButton(.closeButton)?.isHidden = true
        panel.sharingType = .none
        let hosting = FittingHostingView(rootView: CapturePanelView(session: self))
        panel.contentView = hosting
        hosting.fitWindow()
        if let screen = NSScreen.main?.visibleFrame {
            panel.setFrameTopLeftPoint(NSPoint(x: screen.maxX - panel.frame.width - 24, y: screen.maxY - 24))
        }
        panel.orderFrontRegardless()
        self.panel = panel
        capturer.start()
        refresh = Task { [weak self] in
            while !Task.isCancelled {
                guard let self else { return }
                let running = await self.check.runningPrograms()
                let check = self.check
                self.installed = await Task.detached { check.installedPrograms() }.value
                self.running = running
                self.installerIsRunning = self.check.installerIsRunning
                if self.gameProgram == nil, let suggested = self.check.suggestedProgramName?.lowercased() {
                    self.gameProgram = running.first { $0.program.name.lowercased() == suggested }
                }
                try? await Task.sleep(for: .seconds(3))
            }
        }
        NSApp.requestUserAttention(.informationalRequest)
    }
}

private struct CapturePanelView: View {
    @Bindable var session: CommunityCheckCaptureSession

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(session.check.title).font(.headline)
            HStack(spacing: 6) {
                if session.installerIsRunning { ProgressView().controlSize(.mini) }
                Text(session.installerIsRunning ? "The installer is running. Follow its steps." : "The installer has finished.")
                    .font(.callout)
            }
            Text("Some installers start a launcher or the game themselves. Play until \(session.check.title) reaches its login screen or menu, or further, and capture what's worth sharing with \(ScreenshotCapturer.hotKeyDescription) or Capture. If the game keeps \(ScreenshotCapturer.hotKeyDescription) for itself, use Capture in \(ScreenshotCapturer.captureDelay) s and switch back to the game, or run `distiller capture` in Terminal.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            gamePicker
            if let problem = session.startProblem {
                Text(problem).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }

            CaptureControls(capturer: session.capturer) { session.compact() }

            Divider()
            Text("Did it reach its login screen or menu? Answering closes everything in the test bottle.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("Cancel") { session.finish(.cancelled) }
                Spacer()
                Button("It Doesn't Work") { session.finish(.doesNotWork) }
                Button("It Works") { session.works() }
                    .buttonStyle(.borderedProminent)
                    .disabled(session.gameProgram == nil)
                    .help(session.gameProgram == nil ? "First choose the game's program." : "")
            }
        }
        .padding(16)
        .frame(width: 380)
        .overlay {
            if session.capturer.flash {
                Color.white.opacity(0.25).allowsHitTesting(false)
            }
        }
    }

    /// Which running program is the game, or start one that's installed.
    @ViewBuilder private var gamePicker: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("The game's program").font(.caption.bold())
            if session.running.isEmpty && session.gameProgram == nil {
                Text("Nothing is running in the test bottle yet, besides the installer.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Picker("The game's program", selection: $session.gameProgram) {
                    Text("Choose…").tag(ProgramInBottle?.none)
                    ForEach(choices) { program in
                        Text(program.program.name).tag(ProgramInBottle?.some(program)).help(program.windowsPath)
                    }
                }
                .labelsHidden()
                if let program = session.gameProgram {
                    Text(program.windowsPath).font(.caption2).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                }
            }
            Menu("Start an Installed Program") {
                if session.installed.programs.isEmpty {
                    Text("No programs are installed yet")
                }
                ForEach(session.installed.programs.prefix(30)) { program in
                    Button(program == session.installed.suggested ? "\(program.windowsPath) (suggested)" : program.windowsPath) {
                        session.start(program)
                    }
                }
            }
            .controlSize(.small)
            .fixedSize()
        }
    }

    /// The running programs, plus the chosen one if it isn't among them (just started).
    private var choices: [ProgramInBottle] {
        var list = session.running
        if let chosen = session.gameProgram, !list.contains(chosen) { list.insert(chosen, at: 0) }
        return list
    }
}

