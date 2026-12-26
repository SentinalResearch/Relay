import RelayCore
import RelayUI
import SwiftUI

struct SettingsView: View {
    @Environment(PhoneLink.self) private var link
    @Environment(LocalStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @AppStorage("theme") private var theme = "system"
    @AppStorage("codeSize") private var codeSize = 12.0
    @AppStorage("codeWraps") private var codeWraps = false
    @State private var pairing = false
    @State private var adding = false
    @State private var confirmUnpair = false
    @State private var confirmDelete = false

    var body: some View {
        @Bindable var store = store
        NavigationStack {
            Form {
                Section {
                    if let code = link.code {
                        row("desktopcomputer", code.macName, macStatus, on: link.status == .connected)
                        Button("Unpair", role: .destructive) { confirmUnpair = true }.foregroundStyle(Theme.fail)
                    } else { Button { pairing = true } label: { action("Pair your Mac") } }
                } header: { head("Mac") } footer: { if link.code == nil { foot("Full coding sessions, with commands and tests, run on the Mac.") } }

                Section {
                    row("iphone", "Apple on-device", OnDeviceModel.state.says, on: OnDeviceModel.state == .ready)
                    ForEach(store.settings.servers) { s in
                        row("server.rack", s.name, store.problems[s.id] ?? store.models[s.id].map { "\($0.count) model\($0.count == 1 ? "" : "s") at \(host(s))" } ?? "Checking \(host(s))", on: store.models[s.id]?.isEmpty == false)
                            .swipeActions { Button("Remove", role: .destructive) { store.removeServer(s.id) } }
                    }
                    Button { adding = true } label: { action("Add a model server") }
                } header: { head("Models without the Mac") } footer: { foot("These answer directly, even when your Mac app is closed.") }

                Section {
                    TextField("How should it answer? For example: be brief, use Swift.", text: $store.settings.instructions, axis: .vertical).lineLimit(2...6).font(Theme.sans(15))
                    Stepper(value: $store.settings.contextTurns, in: 4...80, step: 4) { Text("Remember \(store.settings.contextTurns) messages").font(Theme.sans(15)) }
                } header: { head("New chats on this phone") }

                Section {
                    DiffView(change: Self.sample).frame(height: codeWraps ? 152 : 100).background(Theme.panel).listRowInsets(EdgeInsets())
                        .environment(\.codeStyle, CodeStyle(size: codeSize, wraps: codeWraps, compact: true)).allowsHitTesting(false).accessibilityHidden(true)
                    HStack(spacing: 14) {
                        Image(systemName: "textformat.size.smaller"); Slider(value: $codeSize, in: 9...18, step: 1) { Text("Code size") }; Image(systemName: "textformat.size.larger")
                    }.foregroundStyle(Theme.t2)
                    Toggle("Wrap long lines", isOn: $codeWraps).font(Theme.sans(15))
                } header: { head("Reading code") }

                Section {
                    Picker("Appearance", selection: $theme) { Text("Match iPhone").tag("system"); Text("Light").tag("light"); Text("Dark").tag("dark") }.pickerStyle(.segmented)
                } header: { head("Appearance") }

                Section {
                    Button("Delete everything kept on this phone", role: .destructive) { confirmDelete = true }.foregroundStyle(store.conversations.isEmpty ? Theme.t3 : Theme.fail).disabled(store.conversations.isEmpty)
                } header: { head("Conversations") } footer: { foot("Conversations on your Mac aren’t affected.\n\nRelay \(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "")") }
            }
            .scrollContentBackground(.hidden).background(Theme.bg).tint(Theme.acc)
            .navigationTitle("Settings").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .confirmationAction) { Button("Done") { dismiss() } } }
            .refreshable { await store.refresh() }
            .task { await store.refresh() }
            .sheet(isPresented: $pairing) { NavigationStack { PairView() } }
            .sheet(isPresented: $adding) { NavigationStack { ServerForm() } }
            .confirmationDialog("Unpair from \(link.code?.macName ?? "your Mac")?", isPresented: $confirmUnpair, titleVisibility: .visible) {
                Button("Unpair", role: .destructive) { PairingStore.write(nil); link.forget() }
            } message: { Text("To use it again you’ll scan a new code. Also remove this phone in Relay on your Mac.") }
            .confirmationDialog("Delete \(store.conversations.count) conversations?", isPresented: $confirmDelete, titleVisibility: .visible) {
                Button("Delete", role: .destructive) { store.deleteAll() }
            } message: { Text("They’re only on this phone, so this can’t be undone. Files the agent edited stay as they are.") }
        }
    }

    private static let sample = FolderTools.diff("greet.swift", "func greet(_ name: String) -> String {\n    \"Hi \" + name\n}", "func greet(_ name: String) -> String {\n    \"Hello, \\(name.capitalized). Good to see you.\"\n}")
    private func host(_ e: Endpoint) -> String { URL(string: e.base)?.host() ?? e.base }
    private var macStatus: String {
        switch link.status { case .connected: link.state.engine; case .connecting: "Connecting"; case .offline(let why): why; case .unpaired: "" }
    }
    private func head(_ s: String) -> some View { Text(s).font(Theme.sans(14, .semibold)).foregroundStyle(Theme.t1).textCase(nil) }
    private func foot(_ s: String) -> some View { Text(s).font(Theme.sans(12.5)).foregroundStyle(Theme.t3) }
    private func action(_ s: String) -> some View { Text(s).font(Theme.sans(15, .medium)).foregroundStyle(Theme.acc) }
    private func row(_ icon: String, _ title: String, _ detail: String, on: Bool) -> some View {
        HStack(spacing: 12) {
            Image(systemName: icon).font(.system(size: 16)).foregroundStyle(on ? Theme.acc : Theme.t3).frame(width: 24)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Theme.sans(15, .medium)).lineLimit(1)
                Text(detail).font(Theme.sans(12.5)).foregroundStyle(Theme.t2).fixedSize(horizontal: false, vertical: true)
            }
        }.padding(.vertical, 2)
    }
}

struct ServerForm: View {
    @Environment(LocalStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    @State private var address = ""
    @State private var name = ""
    @State private var key = ""
    @State private var problem = ""
    @State private var checking = false
    @FocusState private var focused: Bool

    var body: some View {
        Form {
            Section {
                TextField("192.168.1.20 or https://…", text: $address).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().font(Theme.mono(15)).focused($focused)
                TextField("Name (optional)", text: $name).font(Theme.sans(15))
                SecureField("API key, if it needs one", text: $key).font(Theme.sans(15))
            } footer: {
                VStack(alignment: .leading, spacing: 10) {
                    if !problem.isEmpty { Text(problem).font(Theme.sans(14)).foregroundStyle(Theme.fail) }
                    if !key.isEmpty, address.hasPrefix("http://") { Text("This address isn’t encrypted. Only send a key over a network you trust.").foregroundStyle(Theme.fail) }
                    Text("For Ollama on a Mac: open Ollama’s settings and turn on “Expose Ollama to the network”. Then type the Mac’s address here. Away from home, use its Tailscale address.")
                }.font(Theme.sans(13)).foregroundStyle(Theme.t2).padding(.top, 6)
            }
        }
        .scrollContentBackground(.hidden).background(Theme.bg)
        .navigationTitle("Add a model server").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) { if checking { ProgressView() } else { let empty = address.trimmingCharacters(in: .whitespaces).isEmpty; Button("Add") { add() }.foregroundStyle(empty ? Theme.t3.opacity(0.5) : Theme.acc).disabled(empty) } }
        }
        .onAppear { focused = true }
    }
    private func add() {
        checking = true; problem = ""
        Task {
            do { try await store.addServer(address, name: name.trimmingCharacters(in: .whitespaces), key: key); dismiss() } catch { problem = error.localizedDescription }
            checking = false
        }
    }
}
