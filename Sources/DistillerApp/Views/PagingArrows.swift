import SwiftUI

/// Previous and next buttons over a picture's left and right edges, as in Photos: shown while
/// the pointer is over it, hidden at the first and last picture. With `keyboard`, the ← and →
/// keys work too (for the enlarged views, where nothing else uses them).
struct PagingArrows: ViewModifier {
    @Binding var index: Int
    let count: Int
    var keyboard = false
    @State private var hovering = false

    func body(content: Content) -> some View {
        content
            .overlay {
                if count > 1 {
                    HStack {
                        arrow("chevron.left", to: index - 1, key: .leftArrow, help: "Previous screenshot")
                        Spacer()
                        arrow("chevron.right", to: index + 1, key: .rightArrow, help: "Next screenshot")
                    }
                    .padding(.horizontal, 10)
                }
            }
            .onHover { hovering = $0 }
    }

    @ViewBuilder private func arrow(_ symbol: String, to target: Int, key: KeyEquivalent, help: String) -> some View {
        let available = (0..<count).contains(target)
        let button = Button { index = target } label: {
            Image(systemName: symbol)
                .font(.title3.weight(.semibold))
                .foregroundStyle(.white)
                .frame(width: 32, height: 32)
                .background(.black.opacity(0.45), in: RoundedRectangle(cornerRadius: 7))
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .opacity(available && hovering ? 1 : 0)
        .disabled(!available)
        .help(help)
        .animation(.easeOut(duration: 0.12), value: hovering)
        if keyboard {
            button.keyboardShortcut(key, modifiers: [])
        } else {
            button
        }
    }
}

extension View {
    func pagingArrows(index: Binding<Int>, count: Int, keyboard: Bool = false) -> some View {
        modifier(PagingArrows(index: index, count: count, keyboard: keyboard))
    }
}
