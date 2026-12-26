import RelayCore
import RelayUI
import SwiftUI

struct IndexItem: Identifiable { var place: Place, summary: ConversationSummary; var id: String { summary.id } }

/// One folder and every session in it, newest first.
struct Project: Identifiable, Hashable {
    struct Key: Hashable { var place: Place, directory: String }
    var key: Key, name: String
    var id: Key { key }
}

/// Everything there is: what needs an answer, then projects, then chats.
struct IndexView: View {
    var items: [IndexItem], shown: Bool
    @Binding var finding: String
    var new: (Mode, Project.Key?) -> Void, pick: (IndexItem) -> Void, change: (Change, Filing) -> Void, settings: () -> Void, close: () -> Void
    private enum Page: Hashable { case projects, chats, project(Project) }

    @Environment(PhoneLink.self) private var link
    @Environment(LocalStore.self) private var store
    @State private var query = ""
    @State private var path: [Page] = []
    @State private var renaming: Filing?
    @State private var deleting: Filing?
    @FocusState private var searching: Bool

    // MARK: What there is

    /// The Mac's can only be answered while it can be reached.
    private var approvals: [(Place, ApprovalRequest)] { (link.status == .connected ? link.state.approvals : []).map { (.mac, $0) } + store.approvals.map { (.phone, $0) } }
    private var waiting: Set<String> { Set((link.state.approvals + store.approvals).map(\.threadID) + link.state.questions.map(\.threadID)) }
    private var chats: [IndexItem] { pinnedFirst(items.filter { $0.summary.mode == .chat }) }
    private func pinnedFirst(_ all: [IndexItem]) -> [IndexItem] { all.filter { $0.summary.pinned == true } + all.filter { $0.summary.pinned != true } }
    private func key(_ i: IndexItem) -> Project.Key { .init(place: i.place, directory: i.summary.directory ?? "") }
    private func name(_ k: Project.Key) -> String { (k.place == .mac ? k.directory.split(separator: "/").last.map(String.init) : store.folderName(k.directory)) ?? "No folder" }
    private var projects: [Project] {
        var seen: Set<Project.Key> = []
        return items.filter { $0.summary.mode == .code && seen.insert(key($0)).inserted }.map { Project(key: key($0), name: name(key($0))) }
    }
    private func sessions(_ p: Project) -> [IndexItem] { items.filter { $0.summary.mode == .code && key($0) == p.key } }
    private var found: [IndexItem] {
        items.filter { $0.summary.title.localizedCaseInsensitiveContains(query) || $0.summary.mode == .code && name(key($0)).localizedCaseInsensitiveContains(query) }
    }
    private func model(_ i: IndexItem) -> String? {
        guard let m = i.summary.model else { return nil }
        let known = i.place == .phone ? store.models[m.provider] ?? [] : i.summary.mode == .chat ? link.state.chatModels : link.state.codeModels
        return known.first { $0.ref == m }.map { ModelRef(provider: "", id: $0.name).shortName } ?? m.shortName
    }
    private func detail(_ i: IndexItem) -> String {
        let place = i.place == .mac ? "on your Mac" : "on this phone"
        guard i.summary.mode == .code else { return model(i) ?? (i.place == .mac ? "On your Mac" : "On this phone") }
        return model(i).map { "\($0), \(place)" } ?? place.prefix(1).uppercased() + place.dropFirst()
    }

    // MARK: Screens

    var body: some View {
        NavigationStack(path: $path) {
            VStack(spacing: 0) {
                header
                list { if query.isEmpty { overview } else { results } }.refreshable { link.resume(); await store.refresh() }
                buttons
            }
            .background(Theme.rail.ignoresSafeArea()).toolbar(.hidden, for: .navigationBar)
            .navigationDestination(for: Page.self) { page in
                Group {
                    switch page {
                    case .projects: list { ForEach(projects) { projectRow($0) } }.navigationTitle("Projects")
                    case .chats: list { days(chats) }.navigationTitle("Chats")
                    case .project(let p):
                        VStack(spacing: 0) {
                            list { ForEach(pinnedFirst(sessions(p))) { row($0) } }
                            // Only a folder that can still be opened.
                            if p.key.place == .phone ? store.folderName(p.key.directory) != nil : link.status == .connected && link.state.folders.contains(p.key.directory) {
                                button("chevron.left.forwardslash.chevron.right", "New session here") { new(.code, p.key) }.padding(.horizontal, 16).padding(.vertical, 10)
                            }
                        }.navigationTitle(p.name)
                    }
                }.navigationBarTitleDisplayMode(.inline).background(Theme.rail.ignoresSafeArea())
            }
        }
        .filing(renaming: $renaming, deleting: $deleting, change: change)
        .onChange(of: shown) { _, on in if on { path = []; query = finding; finding = "" } else { searching = false } }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 0) {
                RelayMark(size: 21).padding(.trailing, 9)
                Text("Relay").font(Theme.sans(22, .bold)).kerning(-0.7).accessibilityAddTraits(.isHeader)
                Spacer()
                icon("gearshape", "Settings", settings)
                icon("xmark", "Close", close).padding(.trailing, -12)
            }.frame(height: 48)
            HStack(spacing: 8) {
                Image(systemName: "magnifyingglass").font(.system(size: 14)).foregroundStyle(Theme.t3)
                TextField("Search", text: $query).font(Theme.sans(16)).submitLabel(.done).autocorrectionDisabled().focused($searching)
                if !query.isEmpty { Button { query = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(Theme.t3).frame(width: 30, height: 40) }.buttonStyle(.plain).accessibilityLabel("Clear search") }
            }.padding(.horizontal, 14).frame(height: 42).background(Theme.line.opacity(0.5), in: .capsule)
            if let away { Text(away).font(Theme.sans(13)).foregroundStyle(Theme.t2).padding(.horizontal, 4).fixedSize(horizontal: false, vertical: true) }
        }.padding(.horizontal, 20).padding(.bottom, 8)
    }
    private var away: String? {
        switch link.status {
        case .unpaired, .connected: nil
        case .connecting: "Finding your Mac"
        case .offline(let why): why == "Paused" ? nil : why
        }
    }
    private func icon(_ name: String, _ label: String, _ go: @escaping () -> Void) -> some View {
        Button(action: go) { Image(systemName: name).font(.system(size: 18, weight: .medium)).frame(width: 44, height: 44).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel(label)
    }
    private var buttons: some View {
        HStack(spacing: 10) {
            button("square.and.pencil", "New chat") { new(.chat, nil) }
            button("chevron.left.forwardslash.chevron.right", "New code") { new(.code, nil) }
        }.padding(.horizontal, 16).padding(.vertical, 10)
    }
    private func button(_ icon: String, _ label: String, _ go: @escaping () -> Void) -> some View {
        Button(action: go) {
            HStack(spacing: 8) { Image(systemName: icon).font(.system(size: 15, weight: .semibold)).foregroundStyle(Theme.acc); Text(label).font(Theme.sans(16, .semibold)).lineLimit(1) }
                .frame(maxWidth: .infinity, minHeight: 50).background(Theme.panel, in: .capsule).overlay { Capsule().stroke(Theme.line) }.contentShape(Capsule())
        }.buttonStyle(.plain)
    }

    private func list(@ViewBuilder _ rows: () -> some View) -> some View {
        List { rows().listRowInsets(.init(top: 0, leading: 20, bottom: 0, trailing: 20)).listRowSeparator(.hidden).listRowBackground(Color.clear) }
            .listStyle(.plain).scrollContentBackground(.hidden).environment(\.defaultMinListRowHeight, 10).scrollDismissesKeyboard(.immediately)
    }

    @ViewBuilder private var overview: some View {
        if let (place, r) = approvals.first {
            IndexApproval(request: r, title: items.first { $0.id == r.threadID }.map(where_) ?? "", more: approvals.count - 1) { d in
                if place == .phone { store.decide(r, d) } else { link.send(.decide(r, d)) }
            } open: { if let i = items.first(where: { $0.id == r.threadID }) { pick(i) } }.id(r.id).padding(.top, 6)
        } else if link.status == .connected, let q = link.state.questions.first, let i = items.first(where: { $0.id == q.threadID }) {
            Button { pick(i) } label: {
                HStack { VStack(alignment: .leading, spacing: 3) { Text("Has a question for you").font(Theme.sans(16, .semibold)); Text(where_(i)).font(Theme.sans(13.5)).foregroundStyle(Theme.t2).lineLimit(1) }; Spacer(); chevron }
                    .padding(14).overlay { RoundedRectangle(cornerRadius: 14).stroke(Theme.acc) }.contentShape(Rectangle())
            }.buttonStyle(.plain).padding(.top, 6)
        }
        let projects = projects, chats = chats
        if projects.isEmpty, chats.isEmpty { Text("Your projects and chats will appear here.").font(Theme.sans(15)).foregroundStyle(Theme.t3).padding(.top, 24) }
        if !projects.isEmpty {
            head("Projects", all: projects.count > 4 ? .projects : nil)
            ForEach(projects.prefix(4)) { projectRow($0) }
        }
        if !chats.isEmpty {
            head("Chats", all: chats.count > 6 ? .chats : nil)
            ForEach(chats.prefix(6)) { row($0) }
        }
    }
    @ViewBuilder private var results: some View {
        let found = found
        if found.isEmpty { Text("No matches.").font(Theme.sans(15)).foregroundStyle(Theme.t3).padding(.top, 20) }
        ForEach(found) { row($0, folder: true) }
    }
    @ViewBuilder private func days(_ all: [IndexItem]) -> some View {
        let day = Calendar.current, week = Date().addingTimeInterval(-7 * 86400), names = ["Pinned", "Today", "Yesterday", "Last 7 days", "Earlier"]
        let sorted = Dictionary(grouping: all) { i in let d = i.summary.updated; return i.summary.pinned == true ? 0 : day.isDateInToday(d) ? 1 : day.isDateInYesterday(d) ? 2 : d > week ? 3 : 4 }
        ForEach(names.indices.filter { sorted[$0] != nil }, id: \.self) { n in
            Text(names[n]).font(Theme.sans(13, .semibold)).foregroundStyle(Theme.t3).padding(.top, 18).padding(.bottom, 6).accessibilityAddTraits(.isHeader)
            ForEach(sorted[n]!) { row($0) }
        }
    }
    private func where_(_ i: IndexItem) -> String { i.summary.mode == .code ? "\(i.summary.title), in \(name(key(i)))" : i.summary.title }

    // MARK: Rows

    private var chevron: some View { Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.t3) }
    private func head(_ s: String, all: Page?) -> some View {
        HStack {
            Text(s).font(Theme.sans(19, .bold)).kerning(-0.4).accessibilityAddTraits(.isHeader)
            Spacer()
            if let all { Button { path.append(all) } label: { Text("See all").font(Theme.sans(14)).foregroundStyle(Theme.t2).frame(minHeight: 44).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel("See all \(s.lowercased())") }
        }.frame(minHeight: 44).padding(.top, 12)
    }
    private func projectRow(_ p: Project) -> some View {
        let all = sessions(p), last = all.first { $0.summary.running } ?? all[0]
        return Button { path.append(.project(p)) } label: {
            entry(p.name, last.summary.title, detail(last), last, asks: all.contains { waiting.contains($0.id) })
        }.buttonStyle(.plain)
    }
    private func row(_ i: IndexItem, folder: Bool = false) -> some View {
        Button { pick(i) } label: { entry(i.summary.title, folder && i.summary.mode == .code ? "In \(name(key(i)))" : nil, detail(i), i, asks: waiting.contains(i.id)) }.buttonStyle(.plain)
            .swipeActions(allowsFullSwipe: false) {
                // Not marked destructive: that would take the row away before anyone has said yes.
                if deletes(i) { Button("Delete") { deleting = filing(i) }.tint(.red) }
                if ready(i) {
                    Button(i.summary.pinned == true ? "Unpin" : "Pin") { change(.pin(i.summary.pinned != true), filing(i)) }.tint(Theme.acc)
                }
            }
            .contextMenu { FilingButtons(pinned: i.summary.pinned == true, ready: ready(i), deletes: deletes(i)) { renaming = filing(i) } pin: { change(.pin($0), filing(i)) } delete: { deleting = filing(i) } }
    }
    private func filing(_ i: IndexItem) -> Filing { .init(id: i.id, title: i.summary.title, place: i.place) }
    private func ready(_ i: IndexItem) -> Bool { Changer(link: link, store: store).can(i.place) }
    private func deletes(_ i: IndexItem) -> Bool { Changer(link: link, store: store).canDelete(i.place) }
    private func entry(_ title: String, _ second: String?, _ detail: String, _ i: IndexItem, asks: Bool) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 8) {
                Text(title).font(Theme.sans(16, .semibold)).lineLimit(1)
                if second == nil || !query.isEmpty, i.summary.pinned == true { Image(systemName: "pin.fill").font(.system(size: 11)).foregroundStyle(Theme.t3).accessibilityLabel("Pinned") }
                Spacer(minLength: 8)
                if asks { Text("Needs you").font(Theme.sans(13, .medium)).foregroundStyle(Theme.acc) }
                else if i.summary.running { FlowLine(moving: shown).frame(width: 40, height: 8); Text("Working").font(Theme.sans(13)) }
                else { TimelineView(.everyMinute) { t in Text(agoText(i.summary.updated, now: max(t.date, Date()))).font(Theme.sans(13)).foregroundStyle(Theme.t3) } }
            }
            if let second { Text(second).font(Theme.sans(14)).foregroundStyle(Theme.t2).lineLimit(1) }
            Text(detail).font(Theme.sans(13)).foregroundStyle(Theme.t3).lineLimit(1)
        }
        .padding(.vertical, 11).frame(maxWidth: .infinity, alignment: .leading).overlay(alignment: .top) { Rectangle().fill(Theme.line).frame(height: 1) }.contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Answers a request without opening its chat, when all of it fits here.
private struct IndexApproval: View {
    var request: ApprovalRequest, title: String, more: Int
    var decide: (ApprovalRequest.Decision) -> Void, open: () -> Void
    @Environment(\.codeStyle) private var style
    @State private var sent = false
    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Button(action: open) {
                HStack {
                    VStack(alignment: .leading, spacing: 3) { Text("Needs your OK").font(Theme.sans(16, .semibold)); Text(title).font(Theme.sans(13.5)).foregroundStyle(Theme.t2).lineLimit(1) }
                    Spacer(minLength: 8)
                    if more > 0 { Text("\(more) more after this").font(Theme.sans(13)).foregroundStyle(Theme.t3) }
                    Image(systemName: "chevron.right").font(.system(size: 12, weight: .semibold)).foregroundStyle(Theme.t3)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).accessibilityHint("Opens the chat")
            Text(request.headline).font(Theme.sans(13.5)).foregroundStyle(Theme.t2)
            if request.fitsCard {
                Text(request.resources.joined(separator: "\n")).font(Theme.mono(13)).fixedSize(horizontal: false, vertical: true)
                if let c = request.changes.first {
                    DiffView(change: c).frame(height: CGFloat(c.patchLines.count) * (style.wraps ? 38 : style.size + 6.5) + 16).background(Theme.bg, in: .rect(cornerRadius: 7)).clipShape(.rect(cornerRadius: 7))
                }
                HStack(spacing: 8) { button("Reject", false) { go(.reject) }; button("Allow", true) { go(.once) } }.disabled(sent).opacity(sent ? 0.5 : 1)
            } else {
                Text(request.resources.first.map { r in request.resources.count > 1 ? "\(r)\nand \(request.resources.count - 1) more" : r } ?? "").font(Theme.mono(13)).lineLimit(3)
                button("Review", true, open)
            }
        }
        .padding(14).background(Theme.panel, in: .rect(cornerRadius: 14)).overlay { RoundedRectangle(cornerRadius: 14).stroke(Theme.acc) }
    }
    private func button(_ s: String, _ primary: Bool, _ act: @escaping () -> Void) -> some View {
        Button(action: act) {
            Text(s).font(Theme.sans(15, .semibold)).foregroundStyle(primary ? .white : Theme.t1).frame(maxWidth: .infinity, minHeight: 44)
                .background(primary ? Theme.acc : .clear, in: .rect(cornerRadius: 12)).overlay { if !primary { RoundedRectangle(cornerRadius: 12).stroke(Theme.line) } }.contentShape(Rectangle())
        }.buttonStyle(.plain)
    }
    private func go(_ d: ApprovalRequest.Decision) {
        sent = true; decide(d)
        // Still here after a while means the answer didn't arrive.
        Task { try? await Task.sleep(for: .seconds(5)); sent = false }
    }
}

/// Dashes along one line, for a row that is working. Core Animation moves them.
struct FlowLine: UIViewRepresentable {
    var moving: Bool
    @Environment(\.accessibilityReduceMotion) private var still
    func makeUIView(context _: Context) -> Line { Line() }
    func updateUIView(_ v: Line, context _: Context) { v.moving = moving && !still }
    final class Line: UIView {
        override class var layerClass: AnyClass { CAShapeLayer.self }
        var moving = false { didSet { if moving != oldValue { run() } } }
        override func layoutSubviews() {
            super.layoutSubviews()
            guard let l = layer as? CAShapeLayer else { return }
            let p = CGMutablePath(); p.move(to: .init(x: 1, y: bounds.midY)); p.addLine(to: .init(x: bounds.maxX - 1, y: bounds.midY))
            l.path = p; l.lineWidth = 2; l.lineCap = .round; l.lineDashPattern = [7, 9]; l.strokeColor = UIColor(Theme.acc).resolvedColor(with: traitCollection).cgColor
        }
        private func run() {
            layer.removeAnimation(forKey: "flow")
            guard moving else { return }
            let a = CABasicAnimation(keyPath: "lineDashPhase"); a.fromValue = 0; a.toValue = -16; a.duration = 0.9; a.repeatCount = .infinity; a.isRemovedOnCompletion = false
            layer.add(a, forKey: "flow")
        }
    }
}
