import ArgumentParser
import DistillerCore
import Foundation

/// `distiller capture`: the community check panel's Capture button, from a terminal.
struct CaptureCommand: ParsableCommand {
    static let configuration = CommandConfiguration(
        commandName: "capture",
        abstract: "Capture the game's window in the app's open capture panel.",
        discussion: """
        Asks the Distiller app's open capture panel (the community check's, or Play and Capture \
        in the Submit window) to capture the game's window, like its Capture button. Use it when the game keeps ⌃⌥⌘S for itself: run it from a terminal \
        on another display or Space, or with --delay and switch back \
        to the game before it fires.
        """
    )

    @Option(help: "Seconds to wait before capturing (0–\(CaptureRequest.maxDelay)).")
    var delay: Int = 0

    func validate() throws {
        guard (0...CaptureRequest.maxDelay).contains(delay) else {
            throw ValidationError("--delay must be 0 to \(CaptureRequest.maxDelay) seconds.")
        }
    }

    /// The panel's answers, delivered on this thread's run loop.
    private final class Reply: @unchecked Sendable {
        var status: CaptureRequest.Status?
        var message: String?
    }

    func run() throws {
        let id = UUID().uuidString
        let reply = Reply()
        let center = DistributedNotificationCenter.default()
        let observer = center.addObserver(forName: CaptureRequest.reply, object: nil, queue: nil) { note in
            guard note.userInfo?[CaptureRequest.idKey] as? String == id,
                  let raw = note.userInfo?[CaptureRequest.statusKey] as? String,
                  let status = CaptureRequest.Status(rawValue: raw) else { return }
            reply.status = status
            reply.message = note.userInfo?[CaptureRequest.messageKey] as? String
        }
        defer { center.removeObserver(observer) }
        center.postNotificationName(
            CaptureRequest.request, object: nil,
            userInfo: [CaptureRequest.idKey: id, CaptureRequest.delayKey: delay], deliverImmediately: true
        )

        func wait(seconds: Double, until done: () -> Bool) {
            let deadline = Date().addingTimeInterval(seconds)
            while !done(), Date() < deadline {
                RunLoop.current.run(mode: .default, before: Date().addingTimeInterval(0.1))
                Thread.sleep(forTimeInterval: 0.05)
            }
        }
        wait(seconds: 3) { reply.status != nil }
        guard reply.status != nil else {
            print("No capture panel is open in the Distiller app. Open one (Submit to Community… ▸ Run Community Check…, or Play and Capture… once the check has passed), then run this while the game is showing.")
            throw ExitCode.failure
        }
        if delay > 0 { print("Capturing in \(delay) second\(delay == 1 ? "" : "s")…") }
        wait(seconds: Double(delay) + 20) { reply.status == .captured || reply.status == .failed }
        switch reply.status {
        case .captured:
            print(reply.message ?? "Captured.")
        case .failed:
            print(reply.message ?? "The capture didn't work.")
            throw ExitCode.failure
        default:
            print("Distiller didn't say whether the capture worked. Check the community check panel.")
            throw ExitCode.failure
        }
    }
}
