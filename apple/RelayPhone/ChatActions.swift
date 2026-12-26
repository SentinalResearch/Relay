import RelayCore
import RelayUI
import SwiftUI

/// Changes a conversation where it lives: on this phone, or on the Mac.
@MainActor struct Changer {
    var link: PhoneLink, store: LocalStore
    /// A Mac that can't be reached, or has an earlier Relay, only takes messages.
    func can(_ p: Place) -> Bool { p == .phone || link.canChange }
    /// False if it couldn't be asked for.
    @discardableResult func make(_ c: Change, to id: String, at p: Place) -> Bool {
        if p == .phone { store.apply(c, to: id); return true }
        return c == .delete ? link.delete(id) : link.send(.change(conversationID: id, c))
    }
    /// Deleting doesn't need the Mac right away.
    func canDelete(_ p: Place) -> Bool { p == .phone || link.canDelete }
}

/// The parts of a conversation's menu that work for any of them.
struct FilingButtons: View {
    var pinned: Bool, ready: Bool, deletes: Bool
    var rename: () -> Void, pin: (Bool) -> Void, delete: () -> Void
    var body: some View {
        Group {
            Button("Rename…", systemImage: "pencil", action: rename)
            Button(pinned ? "Unpin" : "Pin to Top", systemImage: pinned ? "pin.slash" : "pin") { pin(!pinned) }
        }.disabled(!ready)
        Button("Delete…", systemImage: "trash", role: .destructive, action: delete).disabled(!deletes)
    }
}

/// What is being renamed or deleted, and where it is.
struct Filing: Identifiable, Equatable { var id: String, title: String, place: Place }
extension View {
    /// Asks for a new name, or whether to really delete.
    func filing(renaming: Binding<Filing?>, deleting: Binding<Filing?>, change: @escaping (Change, Filing) -> Void) -> some View { modifier(FilingDialogs(renaming: renaming, deleting: deleting, change: change)) }
}
private struct FilingDialogs: ViewModifier {
    @Binding var renaming: Filing?
    @Binding var deleting: Filing?
    var change: (Change, Filing) -> Void
    @State private var name = ""
    @Environment(PhoneLink.self) private var link
    func body(content: Content) -> some View {
        content
            .alert("Rename", isPresented: .init(get: { renaming != nil }, set: { if !$0 { renaming = nil } }), presenting: renaming) { f in
                TextField("Name", text: $name)
                Button("Rename") { change(.rename(name), f) }
                Button("Cancel", role: .cancel) {}
            }
            .onChange(of: renaming) { _, f in if let f { name = f.title } }
            .alert("Delete “\(deleting?.title ?? "")”?", isPresented: .init(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), presenting: deleting) { f in
                Button("Delete", role: .destructive) { change(.delete, f) }
                Button("Cancel", role: .cancel) {}
            } message: { f in Text(f.place == .phone ? "This can’t be undone." : link.canChange ? "It will be deleted from your Mac too. This can’t be undone." : "Your Mac isn’t connected. It will be deleted there the next time it is, unless it’s used there first.") }
    }
}

/// The list above the message box while a command is typed.
struct SlashList: View {
    var items: [Suggestion], height: CGFloat, pick: (Suggestion) -> Void
    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(items.enumerated()), id: \.offset) { i, s in
                    Button { pick(s) } label: {
                        HStack(spacing: 12) {
                            Text(s.label).font(Theme.mono(14, .medium)).foregroundStyle(Theme.acc).lineLimit(1).layoutPriority(1)
                            Text(s.detail).font(Theme.sans(14)).foregroundStyle(Theme.t2).lineLimit(1)
                            Spacer(minLength: 0)
                        }
                        .padding(.horizontal, 16).frame(minHeight: 46).contentShape(Rectangle())
                        .overlay(alignment: .top) { if i > 0 { Rectangle().fill(Theme.line).frame(height: 1).padding(.leading, 16) } }
                    }.buttonStyle(.plain).accessibilityElement(children: .combine)
                }
            }
        }
        .frame(maxHeight: height).fixedSize(horizontal: false, vertical: true).scrollBounceBehavior(.basedOnSize)
        .background(Theme.panel, in: .rect(cornerRadius: 18)).clipShape(.rect(cornerRadius: 18)).overlay { RoundedRectangle(cornerRadius: 18).stroke(Theme.line) }
    }
}

struct InstructionsSheet: View {
    @State var text: String
    var onMac: Bool, save: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: Bool
    var body: some View {
        NavigationStack {
            VStack(alignment: .leading, spacing: 12) {
                TextEditor(text: $text).font(Theme.sans(16)).scrollContentBackground(.hidden).focused($focused).padding(10)
                    .background(Theme.panel, in: .rect(cornerRadius: 14)).overlay { RoundedRectangle(cornerRadius: 14).stroke(Theme.line) }
                Text("For example: answer in French, or act as a strict code reviewer. This only changes this chat\(onMac ? ", here and on your Mac" : "").").font(Theme.sans(13.5)).foregroundStyle(Theme.t2)
            }
            .padding(16).background(Theme.bg).navigationTitle("Instructions").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save(text); dismiss() } }
            }
        }.presentationDetents([.medium, .large]).onAppear { focused = true }
    }
}

/// A file on its way to another app.
struct SharedFile: Identifiable { var url: URL; var id: URL { url }
    /// Named after the conversation, since that is the name it will be saved under.
    static func markdown(_ c: Conversation) throws -> SharedFile {
        let dir = URL.temporaryDirectory.appending(path: "Export"); try? FileManager.default.removeItem(at: dir)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let name = c.title.replacing(#/[\/:\n]/#, with: "-").prefix(80)
        let u = dir.appending(path: "\(name.hasPrefix(".") ? "Chat" : name).md")
        try c.markdown.write(to: u, atomically: true, encoding: .utf8)
        return .init(url: u)
    }
}
struct ShareSheet: UIViewControllerRepresentable {
    var url: URL
    func makeUIViewController(context _: Context) -> UIActivityViewController { UIActivityViewController(activityItems: [url], applicationActivities: nil) }
    func updateUIViewController(_: UIActivityViewController, context _: Context) {}
}
