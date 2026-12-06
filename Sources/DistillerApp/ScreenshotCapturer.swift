import AppKit
import Carbon.HIToolbox
import Observation
import SwiftUI
import DistillerCore

/// Capturing a game's window for sharing, shared by the community check's panel and the
/// Submit window's Capture Screenshots panel: the Capture button, ⌃⌥⌘S from inside the game,
/// Capture in 5 s (for games that keep ⌃⌥⌘S for themselves), `distiller capture` from
/// Terminal (`CaptureRequest`) and, unless the player turns it off, a quiet capture every so
/// often while the game runs. Only one capturer listens at a time.
@MainActor
@Observable
final class ScreenshotCapturer {
    static let hotKeyDescription = "⌃⌥⌘S"
    nonisolated static let captureDelay = 5

    /// The player's captures (normalised JPEGs), in the order taken.
    private(set) var captures: [Data] = []
    private(set) var thumbnails: [NSImage] = []
    /// Captures taken automatically while the game ran, in the order taken.
    private(set) var automatic: [Data] = []
    /// Remembered between panels; on unless the player turns it off.
    var capturesAutomatically: Bool = UserDefaults.standard.object(forKey: ScreenshotCapturer.automaticKey) as? Bool ?? true {
        didSet { UserDefaults.standard.set(capturesAutomatically, forKey: Self.automaticKey) }
    }
    private static let automaticKey = "CommunityCheckCapturesAutomatically"
    private(set) var isCapturing = false
    private(set) var message: String?
    private(set) var flash = false
    /// Seconds left before a delayed capture (Capture in 5 s, or `distiller capture --delay`).
    private(set) var countdown: Int?
    /// The countdown under way; `cancelCountdown` clears it, which stops it.
    @ObservationIgnored private var countdownID: UUID?
    /// Checked when the panel opens; granting it only applies after Distiller restarts.
    let hasScreenRecording = ScreenRecordingAccess.isGranted
    /// How many captures (the player's and automatic ones together) still fit.
    let limit: Int

    /// The program whose window to capture ("Game.exe"); nil for any Windows program's.
    private let programName: () -> String?
    /// Whether the game is running, for automatic captures.
    private let gameIsRunning: () -> Bool

    private var hotKey: GlobalHotKey?
    private var automaticCapture: Task<Void, Never>?
    private var captureRequests: NSObjectProtocol?
    private static weak var listening: ScreenshotCapturer?
    @ObservationIgnored private var overlay: CaptureOverlay?

    /// Swaps `panel` for the compact overlay (`CaptureOverlay`); its expand button brings the
    /// panel back.
    func showOverlay(hiding panel: NSPanel?) {
        guard overlay == nil else { return }
        panel?.orderOut(nil)
        let overlay = CaptureOverlay(capturer: self) { [weak self, weak panel] in
            self?.hideOverlay()
            panel?.orderFrontRegardless()
        }
        overlay.show()
        self.overlay = overlay
    }

    func hideOverlay() {
        overlay?.close()
        overlay = nil
    }

    /// Whether a capture panel is open (only one at a time).
    static var isOpen: Bool { listening != nil }

    init(limit: Int = CommunityMedia.maxCaptures, programName: @escaping () -> String?, gameIsRunning: @escaping () -> Bool) {
        self.limit = limit
        self.programName = programName
        self.gameIsRunning = gameIsRunning
    }

    var canCapture: Bool { !isCapturing && countdown == nil && captures.count + automatic.count < limit }
    var isEmpty: Bool { captures.isEmpty && automatic.isEmpty }

    /// Starts listening for ⌃⌥⌘S and `distiller capture`, and capturing automatically.
    func start() {
        Self.listening = self
        hotKey = GlobalHotKey(keyCode: UInt32(kVK_ANSI_S), modifiers: UInt32(controlKey | optionKey | cmdKey)) { [weak self] in
            self?.capture()
        }
        automaticCapture = Task { [weak self] in await self?.captureAutomatically() }
        captureRequests = DistributedNotificationCenter.default().addObserver(forName: CaptureRequest.request, object: nil, queue: .main) { [weak self] note in
            let id = note.userInfo?[CaptureRequest.idKey] as? String ?? ""
            let delay = min(max(note.userInfo?[CaptureRequest.delayKey] as? Int ?? 0, 0), CaptureRequest.maxDelay)
            MainActor.assumeIsolated { self?.captureOnRequest(id: id, delay: delay) }
        }
    }

    func stop() {
        hideOverlay()
        hotKey = nil
        automaticCapture?.cancel()
        automaticCapture = nil
        if let captureRequests { DistributedNotificationCenter.default().removeObserver(captureRequests) }
        captureRequests = nil
        if Self.listening === self { Self.listening = nil }
    }

    func capture() {
        Task { await takeCapture() }
    }

    /// Waits `seconds`, counting down, so the player can switch back to the game, then captures.
    func capture(after seconds: Int) {
        Task { await takeCapture(after: seconds) }
    }

    /// Stops a timed capture before it's taken.
    func cancelCountdown() {
        countdownID = nil
        countdown = nil
    }

    /// Captures the game's window. Nil when it worked, otherwise what went wrong.
    @discardableResult
    private func takeCapture(after seconds: Int = 0) async -> String? {
        guard canCapture else {
            return captures.count + automatic.count >= limit
                ? "There's no room for more captures (\(CommunityMedia.maxCaptures) at most)."
                : "Another capture is under way."
        }
        if seconds > 0 {
            let id = UUID()
            countdownID = id
            for remaining in stride(from: seconds, to: 0, by: -1) {
                guard countdownID == id else { return "The timed capture was cancelled." }
                countdown = remaining
                try? await Task.sleep(for: .seconds(1))
            }
            guard countdownID == id else { return "The timed capture was cancelled." }
            countdownID = nil
            countdown = nil
            guard canCapture else { return "Another capture is under way." }
        }
        isCapturing = true
        message = nil
        let raw = await GameWindowCapture.capture(programName: programName())
        let jpeg = await Task.detached { raw.flatMap(CommunityMedia.screenshot(from:)) }.value
        isCapturing = false
        guard let jpeg, let image = NSImage(data: jpeg) else {
            let problem = raw == nil
                ? "Couldn't capture the game's window. Is it running? If macOS asked, allow Distiller in System Settings ▸ Privacy & Security ▸ Screen & System Audio Recording, then try again."
                : "The window is too small to capture (it needs to be at least \(CommunityMedia.screenshotMinWidth) pixels wide)."
            message = problem
            NSSound.beep()
            return problem
        }
        captures.append(jpeg)
        thumbnails.append(image)
        NSSound(named: "Pop")?.play()
        flash = true
        try? await Task.sleep(for: .milliseconds(180))
        flash = false
        return nil
    }

    /// A `distiller capture` request: answer at once, then with how it went.
    private func captureOnRequest(id: String, delay: Int) {
        reply(to: id, .accepted, nil)
        Task {
            let problem = await takeCapture(after: delay)
            reply(to: id, problem == nil ? .captured : .failed,
                  problem ?? "Captured (\(captures.count) so far).")
        }
    }

    private func reply(to id: String, _ status: CaptureRequest.Status, _ message: String?) {
        var info: [String: String] = [CaptureRequest.idKey: id, CaptureRequest.statusKey: status.rawValue]
        info[CaptureRequest.messageKey] = message
        DistributedNotificationCenter.default().postNotificationName(CaptureRequest.reply, object: nil, userInfo: info, deliverImmediately: true)
    }

    /// Every `CommunityMedia.automaticCaptureInterval` while the game runs, a quiet capture of
    /// its window, skipping blank ones (loading screens), up to `CommunityMedia.maxAutomaticCaptures`.
    private func captureAutomatically() async {
        while !Task.isCancelled {
            try? await Task.sleep(for: CommunityMedia.automaticCaptureInterval)
            guard !Task.isCancelled else { return }
            guard capturesAutomatically, hasScreenRecording, canCapture,
                  automatic.count < CommunityMedia.maxAutomaticCaptures, gameIsRunning() else { continue }
            let raw = await GameWindowCapture.capture(programName: programName())
            let jpeg = await Task.detached { () -> Data? in
                guard let jpeg = raw.flatMap(CommunityMedia.screenshot(from:)), !CommunityMedia.isMostlyBlank(jpeg) else { return nil }
                return jpeg
            }.value
            if let jpeg, !Task.isCancelled { automatic.append(jpeg) }
        }
    }
}

/// A capture panel's screenshot controls: the latest captures, Capture in 5 s and Capture, the
/// automatic capture setting, and what went wrong.
struct CaptureControls: View {
    @Bindable var capturer: ScreenshotCapturer
    /// Switches the panel to the compact overlay.
    var compact: (() -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if !capturer.hasScreenRecording {
                VStack(alignment: .leading, spacing: 6) {
                    Label("Capturing needs Screen Recording permission for this copy of Distiller. Turn it on; if it's on already, Reset Permission and allow it again. It applies after Distiller restarts. Until then, use the game's own screenshot key.", systemImage: "exclamationmark.triangle")
                        .font(.caption)
                        .foregroundStyle(.orange)
                        .fixedSize(horizontal: false, vertical: true)
                    HStack {
                        Button("Open Privacy Settings") { ScreenRecordingAccess.openSettings() }
                        Button("Reset Permission") { ScreenRecordingAccess.reset() }
                            .help("For when Distiller is switched on in the list but can't capture: another copy of Distiller (a different version or build) was the one allowed")
                    }
                    .controlSize(.small)
                }
            }

            HStack(spacing: 6) {
                if capturer.thumbnails.isEmpty {
                    Text("No screenshots yet").font(.caption).foregroundStyle(.secondary)
                } else {
                    ForEach(Array(capturer.thumbnails.suffix(4).enumerated()), id: \.offset) { _, image in
                        Image(nsImage: image)
                            .resizable()
                            .aspectRatio(16 / 9, contentMode: .fill)
                            .frame(width: 64, height: 36)
                            .clipShape(RoundedRectangle(cornerRadius: 3))
                    }
                    Text("\(capturer.captures.count) taken").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
            }
            .frame(minHeight: 36)

            HStack {
                if let compact {
                    Button(action: compact) {
                        Label("Overlay", systemImage: "rectangle.inset.topright.filled")
                    }
                    .help("Swap this panel for a small overlay with a capture button, for playing full screen on one display. Drag it anywhere; hover over it for more.")
                }
                Spacer()
                if let countdown = capturer.countdown {
                    Button {
                        capturer.cancelCountdown()
                    } label: {
                        Label("Cancel (\(countdown))", systemImage: "xmark.circle").monospacedDigit()
                    }
                    .help("Stop the timed capture; nothing is taken")
                } else {
                    Button {
                        capturer.capture(after: ScreenshotCapturer.captureDelay)
                    } label: {
                        Label("Capture in \(ScreenshotCapturer.captureDelay) s", systemImage: "timer")
                    }
                    .disabled(!capturer.canCapture)
                    .help("Waits \(ScreenshotCapturer.captureDelay) seconds so you can switch back to the game, then captures its window")
                }
                Button {
                    capturer.capture()
                } label: {
                    if capturer.isCapturing {
                        ProgressView().controlSize(.small)
                    } else {
                        Label("Capture", systemImage: "camera")
                    }
                }
                .disabled(!capturer.canCapture)
                .help("Capture the game's window (\(ScreenshotCapturer.hotKeyDescription) works from inside most games; `distiller capture` from Terminal)")
            }

            if capturer.hasScreenRecording {
                Toggle(isOn: $capturer.capturesAutomatically) {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Capture automatically").font(.caption)
                        Text(automaticText)
                            .font(.caption2)
                            .foregroundStyle(.secondary)
                            .fixedSize(horizontal: false, vertical: true)
                    }
                }
                .toggleStyle(.checkbox)
            }

            if let message = capturer.message {
                Text(message).font(.caption).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var automaticText: String {
        let taken = capturer.automatic.count
        let seconds = Int(CommunityMedia.automaticCaptureInterval.components.seconds)
        let counted = taken == 0 ? "" : " \(taken) taken so far."
        return "Every \(seconds) seconds while the game runs, up to \(CommunityMedia.maxAutomaticCaptures). They may not be the best moments, so they're shared only if you capture none yourself.\(counted)"
    }
}

/// A system-wide keyboard shortcut (Carbon `RegisterEventHotKey`), which works while another
/// app, such as a full-screen game, is in front, and needs no Accessibility permission.
/// Unregistered when released.
final class GlobalHotKey {
    private var hotKey: EventHotKeyRef?
    private var handler: EventHandlerRef?
    private let action: @MainActor () -> Void

    init?(keyCode: UInt32, modifiers: UInt32, action: @escaping @MainActor () -> Void) {
        self.action = action
        var eventType = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        let status = InstallEventHandler(GetApplicationEventTarget(), { _, _, userData in
            guard let userData else { return noErr }
            let hotKey = Unmanaged<GlobalHotKey>.fromOpaque(userData).takeUnretainedValue()
            MainActor.assumeIsolated { hotKey.action() }
            return noErr
        }, 1, &eventType, Unmanaged.passUnretained(self).toOpaque(), &handler)
        guard status == noErr else { return nil }
        let id = EventHotKeyID(signature: OSType(0x4453_544C), id: 1) // "DSTL"
        guard RegisterEventHotKey(keyCode, modifiers, id, GetApplicationEventTarget(), 0, &hotKey) == noErr else {
            RemoveEventHandler(handler)
            return nil
        }
    }

    deinit {
        if let hotKey { UnregisterEventHotKey(hotKey) }
        if let handler { RemoveEventHandler(handler) }
    }
}
