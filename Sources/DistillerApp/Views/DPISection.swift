import AppKit
import SwiftUI
import DistillerCore

/// Workshop ▸ Bottle: how big Windows programs in this bottle draw their text and controls
/// (Wine's DPI, `Bottle.dpi`), with a sample at that size. A choice on this Mac, never part of
/// the recipe. With Retina mode on, Windows programs draw at full pixel density, so 192 DPI
/// looks like the Mac's own text size and 96 looks tiny.
struct DPISection: View {
    @Environment(AppModel.self) private var model
    let game: Game
    @State private var dpi: Double = 96
    @State private var loadedFor: String?

    private var saved: Int { model.bottles.first { $0.id == game.bottleID }?.dpi ?? 96 }
    private var retina: Bool { model.engine?.resolve(game.recipe, overrides: game.overrides).retina ?? false }
    private var scale: Double { Double(NSScreen.main?.backingScaleFactor ?? 2) }

    /// Windows draws body text about 12 pixels tall at 96 DPI; with Retina mode on, a Windows
    /// pixel is one of the screen's own, so a point holds `scale` of them.
    private var previewSize: Double { 12 * dpi / 96 / (retina ? scale : 1) }

    var body: some View {
        Section {
            VStack(alignment: .leading, spacing: 6) {
                Label("Text will look like this:", systemImage: "textformat.size")
                    .font(.callout).foregroundStyle(.secondary)
                Text("The quick brown fox jumps over the lazy dog.")
                    .font(.system(size: previewSize))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, minHeight: 64, alignment: .leading)
                    .padding(10)
                    .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
            }
            HStack {
                Slider(value: $dpi, in: Double(Bottle.dpiRange.lowerBound)...Double(Bottle.dpiRange.upperBound), step: 12) { editing in
                    if !editing { apply() }
                }
                TextField("DPI", value: $dpi, format: .number.precision(.fractionLength(0)))
                    .labelsHidden()
                    .frame(width: 56)
                    .multilineTextAlignment(.trailing)
                    .onSubmit {
                        dpi = min(max(dpi.rounded(), Double(Bottle.dpiRange.lowerBound)), Double(Bottle.dpiRange.upperBound))
                        apply()
                    }
                Text("DPI")
            }
            HStack {
                Text("\(Int((dpi / 96 * 100).rounded()))% in Windows" + (retina ? " · \(Int((dpi / 96 / scale * 100).rounded()))% of the Mac's size" : ""))
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if retina && Int(dpi) != Int(96 * scale) {
                    Button("Match the Mac (\(Int(96 * scale)))") { dpi = 96 * scale; apply() }
                }
                Button("Use Default (96)") { dpi = 96; apply() }
                    .disabled(Int(dpi) == 96 && saved == 96)
            }
        } header: {
            Text("Text size")
        } footer: {
            Text(retina
                 ? "Retina mode is on, so Windows programs draw at your display's full pixel density: raise the DPI to make their text and controls bigger (\(Int(96 * scale)) matches the Mac's own size). Applies the next time the game starts; programs that ignore Windows' DPI keep their own size."
                 : "How big Windows programs draw their text and controls (96 is Windows' 100%). Applies the next time the game starts; programs that ignore Windows' DPI keep their own size.")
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
