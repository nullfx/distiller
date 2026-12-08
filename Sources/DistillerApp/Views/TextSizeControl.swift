import AppKit
import SwiftUI
import DistillerCore

/// Settings ▸ Performance & display, under Retina resolution: how big Windows programs in the
/// game's bottle draw their text and controls (Wine's DPI, `Bottle.dpi`), with a preview at that
/// size. Saved for the bottle on this Mac, never in the recipe. With Retina mode on, Windows
/// programs draw at full pixel density, so the Mac's own size is 96 × the screen's scale.
struct TextSizeControl: View {
    @Environment(AppModel.self) private var model
    let game: Game
    /// The form's Retina switch, so the preview follows it before the recipe is saved.
    let retina: Bool
    @State private var dpi: Double = 96
    @State private var loadedFor: String?

    static let sample = "Lorem ipsum dolor sit amet, consectetur adipiscing elit. Sed do eiusmod tempor incididunt ut labore et dolore magna aliqua."

    private var saved: Int { model.bottles.first { $0.id == game.bottleID }?.dpi ?? 96 }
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
                Slider(value: $dpi, in: range, step: 12) { editing in
                    if !editing { apply() }
                }
                .labelsHidden()
                .frame(maxWidth: .infinity)
                TextField("DPI", value: $dpi, format: .number.precision(.fractionLength(0)))
                    .labelsHidden()
                    .frame(width: 52)
                    .multilineTextAlignment(.trailing)
                    .onSubmit {
                        dpi = min(max(dpi.rounded(), range.lowerBound), range.upperBound)
                        apply()
                    }
                Text("DPI").foregroundStyle(.secondary)
            }
            HStack {
                Text("\(Int((dpi / 96 * 100).rounded()))% in Windows · \(Int((dpi / Double(matchesMac) * 100).rounded()))% of the Mac's own text size")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if Int(dpi) != matchesMac {
                    Button("Match the Mac (\(matchesMac))") { dpi = Double(matchesMac); apply() }
                }
                if Int(dpi) != 96 {
                    Button("Windows Default (96)") { dpi = 96; apply() }
                }
            }
            .controlSize(.small)
            Text("Saved for this game's bottle on this Mac, not shared with the recipe. Applies the next time the game starts; games that ignore Windows' DPI keep their own size.")
                .font(.caption).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
        }
        .onAppear(perform: load)
        .onChange(of: game.bottleID) { load() }
    }

    private func load() {
        guard loadedFor != game.bottleID else { return }
        loadedFor = game.bottleID
        dpi = Double(saved)
    }

    private func apply() {
        let value = Int(dpi.rounded())
        guard value != saved else { return }
        model.setDPI(value, for: game)
    }
}
