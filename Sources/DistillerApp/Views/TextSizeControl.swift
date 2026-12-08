import AppKit
import SwiftUI
import DistillerCore

/// Settings ▸ Performance & display, under Retina resolution: how big Windows programs in the
/// game's bottle draw their text and controls (Wine's DPI, `Bottle.dpi`), with a preview at that
/// size. It edits the workshop's `dpi`, which Save applies with the rest of the form; saved for
/// the bottle on this Mac, never in the recipe. With Retina mode on, Windows
/// programs draw at full pixel density, so the Mac's own size is 96 × the screen's scale.
struct TextSizeControl: View {
    /// The form's Retina switch, so the preview follows it before the recipe is saved.
    let retina: Bool
    /// The DPI being edited (Save applies it).
    @Binding var value: Int
    /// The field's text: each keystroke that makes a DPI in range sets `value` at once, so the
    /// form sees the change without Return.
    @State private var text = ""

    static let sample = "Lorem ipsum dolor sit amet, consectetur adipiscing elit. Sed do eiusmod tempor incididunt ut labore et dolore magna aliqua."

    private var dpi: Double { Double(value) }
    private var slider: Binding<Double> {
        Binding(get: { Double(value) }, set: { value = Int($0.rounded()) })
    }
    private var scale: Double { Double(NSScreen.main?.backingScaleFactor ?? 2) }
    private var range: ClosedRange<Double> { Double(Bottle.dpiRange.lowerBound)...Double(Bottle.dpiRange.upperBound) }
    /// Windows draws body text about 12 pixels tall at 96 DPI; with Retina mode on, a Windows
    /// pixel is one of the screen's own, so a point holds `scale` of them.
    private var previewSize: Double { 12 * dpi / 96 / (retina ? scale : 1) }
    private var matchesMac: Int { Int(96 * (retina ? scale : 1)) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Text size in Windows programs")
            Text("Preview of the game's own menus and text at \(Int(dpi)) DPI, as they'll appear on this display:")
                .font(.caption).foregroundStyle(.secondary)
            Text(Self.sample)
                .font(.system(size: previewSize))
                .lineLimit(3)
                .frame(maxWidth: .infinity, minHeight: 64, alignment: .topLeading)
                .padding(10)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            HStack(spacing: 8) {
                Slider(value: slider, in: range, step: 12)
                .labelsHidden()
                .frame(maxWidth: .infinity)
                TextField("DPI", text: $text)
                    .labelsHidden()
                    .frame(width: 52)
                    .multilineTextAlignment(.trailing)
                    .onChange(of: text) {
                        if let typed = Int(text.trimmingCharacters(in: .whitespaces)), Bottle.dpiRange.contains(typed), typed != value {
                            value = typed
                        }
                    }
                    // Leaving the field (or Return) with something out of range shows the DPI in use.
                    .onSubmit { text = String(value) }
                    .onChange(of: value) { if Int(text) != value { text = String(value) } }
                    .onAppear { text = String(value) }
                Text("DPI").foregroundStyle(.secondary)
            }
            HStack {
                Text("\(Int((dpi / 96 * 100).rounded()))% in Windows · \(Int((dpi / Double(matchesMac) * 100).rounded()))% of the Mac's own text size")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if Int(dpi) != matchesMac {
                    Button("Match the Mac (\(matchesMac))") { value = matchesMac }
                }
                if Int(dpi) != 96 {
                    Button("Windows Default (96)") { value = 96 }
                }
            }
            .controlSize(.small)
            Text("Saved for this game's bottle on this Mac when you save, not shared with the recipe. Applies the next time the game starts; games that ignore Windows' DPI keep their own size.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
    }
}
