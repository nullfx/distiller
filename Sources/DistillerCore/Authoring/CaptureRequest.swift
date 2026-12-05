import Foundation

/// `distiller capture` asks the app's open capture panel (`ScreenshotCapturer`) to capture the game's window,
/// for games that keep ⌃⌥⌘S for themselves. The command posts `request` (distributed
/// notifications, delivered immediately so the app gets it in the background); the panel
/// answers with `reply`: `accepted` at once, then `captured` or `failed`. An app without an
/// open panel doesn't answer.
public enum CaptureRequest {
    public static let request = Notification.Name("com.nullfx.distiller.capture")
    public static let reply = Notification.Name("com.nullfx.distiller.capture.reply")
    public static let idKey = "id"
    public static let delayKey = "delay"
    public static let statusKey = "status"
    public static let messageKey = "message"
    /// The longest wait before capturing, in seconds.
    public static let maxDelay = 60

    public enum Status: String, Sendable {
        case accepted, captured, failed
    }
}
