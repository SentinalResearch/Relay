import RelayCore
import RelayUI
import SwiftUI

/// What Relay does, in the middle of the opening screens: requests flow in, answers flow out.
/// The logo draws itself first, then the lines run out of it.
struct OpeningStream: View {
    /// The logo pushes forward again whenever this changes.
    var kick = Mode.chat
    var height: CGFloat, size: CGFloat = 64
    @Environment(\.accessibilityReduceMotion) private var still
    @State private var drawn = 0.0
    @State private var grown = 0.0
    @State private var kicks = 0
    var body: some View {
        ZStack {
            // Drawn once and squeezed, so it keeps flowing while the keyboard opens.
            Stream(moving: !still).frame(height: 250).scaleEffect(y: height / 250).frame(height: height)
                .mask { Rectangle().scaleEffect(x: still ? 1 : grown) }
            LiveMark(size: size, drawn: still ? 1 : drawn, kicks: kicks)
        }
        .accessibilityHidden(true)
        .task {
            guard !still, drawn == 0 else { return }
            withAnimation(.easeOut(duration: 0.6)) { drawn = 1 }
            guard (try? await Task.sleep(for: .seconds(0.5))) != nil else { grown = 1; return }
            kicks += 1
            withAnimation(.easeOut(duration: 0.9)) { grown = 1 }
        }
        .onChange(of: kick) { if !still { kicks += 1 } }
    }
}
