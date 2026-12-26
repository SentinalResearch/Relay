import RelayCore
import RelayUI
import SwiftUI

/// Where a conversation lives and who answers it.
enum Place: String, Hashable, Codable { case mac, phone }

/// The app opens on an empty chat, ready to type. Everything else is one swipe away in the index.
struct HomeView: View {
    private struct Open: Equatable { var place: Place? = nil, id: String? = nil, mode: Mode, key = UUID(), typing = false, project: Project.Key? = nil }

    @Environment(PhoneLink.self) private var link
    @Environment(LocalStore.self) private var store
    @AppStorage("mode") private var mode = Mode.chat
    @State private var open: Open?
    /// The conversation on screen, which may have started after its screen opened.
    @State private var current: String?
    @State private var showIndex = false
    /// What to look for when the index opens.
    @State private var finding = ""
    @State private var showSettings = false
    @State private var drag: CGFloat = 0

    private var items: [IndexItem] {
        (link.state.conversations.map { IndexItem(place: .mac, summary: $0) } + store.conversations.values.map { IndexItem(place: .phone, summary: store.summary($0)) })
            .sorted { $0.summary.updated > $1.summary.updated }
    }
    private var waiting: Set<String> { Set(link.state.approvals.map(\.threadID) + link.state.questions.map(\.threadID) + store.approvals.map(\.threadID)) }

    var body: some View {
        let now = open ?? Open(mode: mode)
        let elsewhere = items.first { waiting.contains($0.id) && $0.id != current }
        GeometryReader { space in
            let width = space.size.width
            let shift = max(0, min(width, (showIndex ? width : 0) + drag))
            ZStack(alignment: .leading) {
                NavigationStack {
                    ConversationScreen(place: now.place, id: now.id, mode: now.id == nil ? mode : now.mode, startsTyping: now.typing, pickMode: $mode, onStart: { current = $0 }, onNew: { start($0, nil) }, onFind: { finding = $0; toggle(true) }, folder: now.project.map { ($0.place, $0.directory) })
                        .id(now.key)
                        .safeAreaInset(edge: .top, spacing: 0) { if let elsewhere { banner(elsewhere) } }
                        .toolbar {
                            ToolbarItem(placement: .topBarLeading) {
                                Button { toggle(true) } label: {
                                    VStack(alignment: .leading, spacing: 6) { Capsule().frame(width: 19, height: 2); Capsule().frame(width: 12, height: 2) }.frame(width: 24, height: 24).overlay(alignment: .topTrailing) { if elsewhere != nil { Circle().fill(Theme.acc).frame(width: 8, height: 8).offset(x: 4, y: -4) } }
                                }.accessibilityLabel("Open index")
                            }
                        }
                }
                .overlay { if shift > 0 { Theme.line.opacity(0.45 * shift / width).ignoresSafeArea() } }
                .offset(x: shift * 0.25).accessibilityHidden(showIndex)
                IndexView(items: items, shown: showIndex, finding: $finding, new: start, pick: show, change: { c, f in if Changer(link: link, store: store).make(c, to: f.id, at: f.place), c == .delete, f.id == current { restart() } }, settings: { showSettings = true }, close: { toggle(false) })
                    .frame(width: width).offset(x: shift - width).allowsHitTesting(showIndex).accessibilityHidden(!showIndex)
            }
            // Only from the edges, so wide code can still be scrolled sideways and rows still swiped.
            .simultaneousGesture(DragGesture(minimumDistance: 14, coordinateSpace: .global)
                .onChanged { g in if starts(g, width) { drag = showIndex ? min(0, g.translation.width) : max(0, g.translation.width) } }
                .onEnded { g in
                    guard starts(g, width) else { return }
                    toggle((showIndex ? width : 0) + g.predictedEndTranslation.width > width / 2)
                })
        }
        .background(Theme.rail.ignoresSafeArea())
        .onAppear { if open == nil { open = now } }
        .sheet(isPresented: $showSettings) { SettingsView() }
    }

    private func toggle(_ on: Bool) {
        if on { UIApplication.shared.sendAction(#selector(UIResponder.resignFirstResponder), to: nil, from: nil, for: nil) }
        withAnimation(.snappy(duration: 0.28)) { showIndex = on; drag = 0 }
    }
    private func starts(_ g: DragGesture.Value, _ width: CGFloat) -> Bool { showIndex ? g.startLocation.x > width - 28 : g.startLocation.x < 28 }
    private func start(_ m: Mode, _ project: Project.Key?) { mode = m; current = nil; open = Open(mode: m, typing: true, project: project); toggle(false) }
    /// The chat behind the index was deleted.
    private func restart() { current = nil; open = Open(mode: mode) }
    private func show(_ i: IndexItem) {
        if i.id != current { current = i.id; open = Open(place: i.place, id: i.id, mode: i.summary.mode) }
        toggle(false)
    }

    private func banner(_ i: IndexItem) -> some View {
        Button { show(i) } label: {
            HStack(spacing: 10) {
                Circle().fill(Theme.acc).frame(width: 8, height: 8)
                Text("Needs your OK").font(Theme.sans(14, .semibold)).layoutPriority(1)
                Text(i.summary.title).font(Theme.sans(14)).foregroundStyle(Theme.t2).lineLimit(1)
                Spacer(minLength: 0); Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.t3)
            }.padding(.horizontal, 14).frame(height: 44).background(Theme.panel, in: .rect(cornerRadius: 14)).contentShape(Rectangle())
        }.buttonStyle(.plain).padding(.horizontal, 12).padding(.vertical, 6)
    }
}
