import CoreImage.CIFilterBuiltins
import RelayCore
import RelayHost
import RelayUI
import SwiftUI

extension View {
    /// Where the keyboard starts in a sheet. Otherwise macOS picks the first button and rings it before anyone has pressed Tab.
    func startsFocus() -> some View { modifier(StartsFocus()) }
}
private struct StartsFocus: ViewModifier {
    @FocusState private var here: Bool
    func body(content: Content) -> some View { content.focusable().focusEffectDisabled().focused($here).defaultFocus($here, true) }
}

/// Shared frame for Settings, Health and Phone.
struct SheetFrame<Content: View>: View {
    @Environment(\.dismiss) private var dismiss
    @Environment(Workspace.self) private var workspace
    var title: String, subtitle: String, width: CGFloat = 560
    /// Sits still under the title while the rest scrolls.
    var tabs: AnyView?
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 4) {
                    (Text(title) + Text(".").foregroundStyle(Theme.acc)).font(Theme.sans(26, .bold)).kerning(-1).startsFocus()
                    Text(subtitle).font(Theme.sans(13)).foregroundStyle(Theme.t2).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("Done") { dismiss() }.buttonStyle(SolidButton()).keyboardShortcut(.cancelAction)
            }.padding(.horizontal, 24).padding(.top, 24).padding(.bottom, tabs == nil ? 18 : 14)
            if let tabs { tabs.padding(.horizontal, 24).padding(.bottom, 12) }
            Rectangle().fill(Theme.line).frame(height: 1)
            ScrollView { VStack(alignment: .leading, spacing: 28) { content }.padding(24).frame(maxWidth: .infinity, alignment: .leading) }
        }
        .alert("Something went wrong", isPresented: .init(get: { workspace.problem != nil }, set: { if !$0 { workspace.problem = nil } })) {} message: { Text(workspace.problem ?? "") }
        .frame(width: width).frame(minHeight: 380, maxHeight: 660).background(Theme.bg).foregroundStyle(Theme.t1)
    }
}

struct Row<Trailing: View>: View {
    var name: String, detail: String = "", dot: Color?
    @ViewBuilder var trailing: Trailing
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 10) {
            if let dot { Circle().fill(dot).frame(width: 7, height: 7).alignmentGuide(.firstTextBaseline) { $0[.bottom] } }
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(Theme.sans(13.5, .medium))
                if !detail.isEmpty { Text(detail).font(Theme.sans(12)).foregroundStyle(Theme.t2).fixedSize(horizontal: false, vertical: true) }
            }
            Spacer(minLength: 12)
            trailing
        }
        .padding(.vertical, 10).overlay(alignment: .bottom) { Rectangle().fill(Theme.line).frame(height: 1) }
    }
}

struct HealthView: View {
    @Environment(Workspace.self) private var workspace
    @Environment(EngineManager.self) private var engine
    @Environment(LinkServer.self) private var phones
    @State private var plan: EngineManager.RollbackPlan?
    @State private var busyRestart = false
    @State private var confirmRestart = false
    private func restart() { busyRestart = true; Task { await engine.restart(); busyRestart = false } }

    var body: some View {
        SheetFrame(title: "System Health", subtitle: "What’s running, and what an update would change before you make it.", width: 620) {
            VStack(alignment: .leading, spacing: 0) {
                Eyebrow("Now").padding(.bottom, 4)
                Row(name: "Engine \(engine.activeVersion ?? "")", detail: engineDetail, dot: engineColor) {
                    Button("Restart") { if engine.isBusy() { confirmRestart = true } else { restart() } }.buttonStyle(SolidButton(primary: false)).disabled(engine.work != nil || busyRestart)
                        .confirmationDialog("An agent is still working", isPresented: $confirmRestart) { Button("Restart Anyway", role: .destructive, action: restart) } message: { Text("Restarting the engine stops it now.") }
                }
                ForEach([Endpoint.ollama, .lmstudio]) { e in
                    let up = workspace.endpoints.contains(e)
                    Row(name: e.name, detail: up ? "\(workspace.chatModels.filter { $0.ref.provider == e.id }.count) models" : "Not running", dot: up ? Theme.acc : Theme.t3) {}
                }
                if !workspace.customEndpoint.base.isEmpty {
                    let up = workspace.endpoints.contains { $0.kind == .custom }
                    Row(name: workspace.customEndpoint.name.isEmpty ? "Custom endpoint" : workspace.customEndpoint.name, detail: up ? workspace.customEndpoint.base : "Not answering at \(workspace.customEndpoint.base)", dot: up ? Theme.acc : Theme.fail) {}
                }
                Row(name: "Phones", detail: phones.problem ?? (phones.devices.isEmpty ? "None paired. Nothing is listening on your network." : "\(phones.connected.count) of \(phones.devices.count) connected"),
                    dot: phones.problem != nil ? Theme.fail : phones.connected.isEmpty ? Theme.t3 : Theme.acc) {}
            }

            if let n = engine.notice { Text(n).font(Theme.sans(13)).foregroundStyle(Theme.t2).padding(.leading, 12).overlay(alignment: .leading) { Rectangle().fill(Theme.acc).frame(width: 2) } }
            if let w = engine.work { progress(w) }

            updates
            versions
        }
        .task { await workspace.refreshModels() }
        .confirmationDialog("Go back to \(engine.previousVersion ?? "")?", isPresented: .init(get: { plan != nil }, set: { if !$0 { plan = nil } }), presenting: plan) { p in
            switch p {
            case .keepsEverything: Button("Go Back") { Task { await engine.rollBack(restoringData: false) } }
            case .losesRecent: Button("Go Back and Lose Newer Sessions", role: .destructive) { Task { await engine.rollBack(restoringData: true) } }
            case .unavailable: Button("OK", role: .cancel) {}
            }
        } message: { p in
            switch p {
            case .keepsEverything: Text("Tested against a copy of your data. All your sessions will still be there.")
            case .losesRecent(let d): Text("The older engine can’t read your newer data. Code sessions since \(d.formatted(date: .abbreviated, time: .shortened)) won’t appear. Your files and chats aren’t affected.")
            case .unavailable: Text("The previous engine didn’t pass its checks, and there’s no earlier copy of your data to return to.")
            }
        }
    }

    private var engineDetail: String {
        switch engine.state {
        case .ready: "Running" + (engine.startedAt.map { " since " + $0.formatted(date: .omitted, time: .shortened) } ?? "") + (engine.activeVersion == engine.bundled?.version ? " · came with Relay" : "")
        case .starting: "Starting"
        case .stopped: "Stopped"
        case .failed(let s): s
        }
    }
    private var engineColor: Color { switch engine.state { case .ready: Theme.acc; case .failed: Theme.fail; default: Theme.t3 } }

    private func progress(_ w: EngineManager.Work) -> some View {
        HStack(spacing: 10) {
            Equalizer()
            switch w {
            case .checking: Text("Looking for updates")
            case .downloading(let p): Text("Downloading"); ProgressView(value: p).tint(Theme.acc).frame(width: 160); Text("\(Int(p * 100))%").font(Theme.mono(11))
            case .testing(let v): Text("Testing \(v) on a copy of your data")
            case .switching(let v): Text("Switching to \(v)")
            }
        }.font(Theme.sans(13)).foregroundStyle(Theme.t2)
    }

    @ViewBuilder private var updates: some View {
        @Bindable var engine = engine
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Eyebrow("Updates")
                Spacer()
                Button("Check now") { Task { await engine.checkForUpdates() } }.buttonStyle(.plain).font(Theme.mono(11)).foregroundStyle(Theme.acc).disabled(engine.work != nil)
            }
            if let r = engine.available {
                VStack(alignment: .leading, spacing: 12) {
                    Text("Engine \(r.version) is available").font(Theme.sans(16, .semibold))
                    if let report = engine.report(r.version) { ReportView(report: report) }
                    else { Text("Relay will download it next to your current engine, check it’s genuine, and try it on a copy of your data. Nothing changes until you switch.").font(Theme.sans(13)).foregroundStyle(Theme.t2) }
                    HStack(spacing: 8) {
                        if let report = engine.report(r.version), engine.binary(r.version) != nil {
                            Button("Switch to \(r.version)") { Task { await engine.use(r.version) } }.buttonStyle(SolidButton()).disabled(!report.isSafe || engine.work != nil || engine.isBusy())
                            Button("Test again") { Task { await engine.test(r.version) } }.buttonStyle(SolidButton(primary: false)).disabled(engine.work != nil)
                        } else {
                            Button("Download and test (\(shortBytes(Int64(r.bytes))))") { Task { await engine.prepare(r) } }.buttonStyle(SolidButton()).disabled(engine.work != nil)
                        }
                    }
                    if engine.isBusy() { Text("Something is still running. You can switch when it’s done.").font(Theme.sans(12)).foregroundStyle(Theme.t3) }
                    if !r.notes.isEmpty { DisclosureGroup("Release notes") { MarkdownView(r.notes).padding(.top, 8) }.font(Theme.sans(13)) }
                }
                .padding(16).overlay { RoundedRectangle(cornerRadius: 12).stroke(Theme.line) }
            } else if let active = engine.activeVersion, let newest = engine.installed.last, EngineManager.isNewer(newest, than: active) {
                Text("\(newest) is still on this Mac. Relay won’t switch to it unless you choose to.").font(Theme.sans(13)).foregroundStyle(Theme.t2)
            } else {
                Text(engine.lastCheck.map { "No newer engine as of \($0.formatted(date: .abbreviated, time: .shortened))." } ?? "Not checked yet.").font(Theme.sans(13)).foregroundStyle(Theme.t2)
            }
            DotPicker([(EngineManager.UpdatePolicy.automatic, "Update when safe"), (.notify, "Tell me"), (.manual, "Only when I check")], selection: $engine.policy, size: 11)
        }
    }

    private var versions: some View {
        VStack(alignment: .leading, spacing: 0) {
            Eyebrow("On this Mac").padding(.bottom, 4)
            ForEach(engine.installed, id: \.self) { v in
                Row(name: v, detail: v == engine.activeVersion ? "In use" : engine.report(v)?.verdict ?? (v == engine.bundled?.version ? "Came with Relay" : "Not tested"), dot: v == engine.activeVersion ? Theme.acc : Theme.line) {
                    HStack(spacing: 8) {
                        if v == engine.previousVersion, let active = engine.activeVersion, EngineManager.isNewer(active, than: v) {
                            Button("Go back…") { Task { plan = await engine.planRollback() } }.buttonStyle(SolidButton(primary: false))
                        } else if v != engine.activeVersion, v != engine.available?.version {
                            if engine.report(v)?.isSafe == true { Button("Use") { Task { await engine.use(v) } }.buttonStyle(SolidButton(primary: false)) }
                            else { Button("Test") { Task { await engine.test(v) } }.buttonStyle(SolidButton(primary: false)) }
                        }
                        if v != engine.activeVersion, v != engine.bundled?.version { Button { engine.removeVersion(v) } label: { Image(systemName: "trash") }.buttonStyle(.plain).foregroundStyle(Theme.t3).accessibilityLabel("Remove \(v)") }
                    }.disabled(engine.work != nil || engine.isBusy())
                }
            }
            Button("Show engine log") { NSWorkspace.shared.activateFileViewerSelecting([engine.paths.log]) }.buttonStyle(.plain).font(Theme.mono(11)).foregroundStyle(Theme.t3).padding(.top, 12)
        }
    }
}

struct ReportView: View {
    var report: EngineReport
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 8) {
                Image(systemName: report.isSafe ? "checkmark.circle.fill" : "exclamationmark.triangle.fill").foregroundStyle(report.isSafe ? Theme.acc : Theme.fail)
                Text(report.verdict).font(Theme.sans(14, .semibold))
            }
            HStack(alignment: .top, spacing: 24) {
                column("Relay features", report.features)
                column("Tried on a copy of your data", report.trials)
            }
            ForEach(report.problems) { p in ForEach(p.details, id: \.self) { d in Text(d).font(Theme.mono(11)).foregroundStyle(Theme.fail).textSelection(.enabled) } }
            if report.comparedWith != nil {
                let n = report.added.count + report.removed.count
                if n == 0 { Text("Nothing else in the engine’s API was added or removed.").font(Theme.sans(12)).foregroundStyle(Theme.t3) }
                else {
                    DisclosureGroup("Elsewhere in the engine: \(report.added.count) added, \(report.removed.count) removed") {
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(report.added, id: \.self) { Text("+ " + $0).foregroundStyle(Theme.t2) }
                            ForEach(report.removed, id: \.self) { Text("− " + $0).foregroundStyle(Theme.fail) }
                        }.font(Theme.mono(10.5)).frame(maxWidth: .infinity, alignment: .leading).padding(.top, 6)
                    }.font(Theme.sans(12)).foregroundStyle(Theme.t3)
                }
            }
        }
    }
    private func column(_ title: String, _ checks: [EngineReport.Check]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Eyebrow(title).padding(.bottom, 2)
            ForEach(checks) { c in
                HStack(alignment: .firstTextBaseline, spacing: 7) {
                    Image(systemName: c.status == .ok ? "checkmark" : "xmark").font(.system(size: 9, weight: .bold)).foregroundStyle(c.status == .ok ? Theme.acc : Theme.fail)
                    Text(c.name).font(Theme.sans(12.5)).fixedSize(horizontal: false, vertical: true)
                }.accessibilityElement(children: .combine).accessibilityValue(c.status == .ok ? "OK" : "Broken")
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }
}

struct SettingsView: View {
    @Environment(Workspace.self) private var workspace
    @Environment(EngineManager.self) private var engine
    @AppStorage("theme") private var theme = "system"
    @State private var name = ""
    @State private var base = ""
    @State private var key = ""
    @State private var status = ""
    @State private var newModel = ""
    @State private var saving = false
    @AppStorage("alerts") private var alerts = true
    @AppStorage("quickAsk") private var quickAsk = true
    @State private var login = LoginItem.on
    @State private var defaults = ""
    @State private var removing: ModelInfo?
    enum Page { case general, models, code }
    @State var page = Page.general

    var body: some View {
        SheetFrame(title: "Settings", subtitle: ["How Relay looks and behaves on this Mac.", "Ollama and LM Studio are found automatically.", "What the agent may use while it works in your folders."][page == .general ? 0 : page == .models ? 1 : 2],
                   tabs: AnyView(DotPicker([(Page.general, "General"), (.models, "Models"), (.code, "Code")], selection: $page, size: 12))) {
            switch page {
            case .general: general
            case .models: models
            case .code: code
            }
        }
        .onAppear { (name, base) = workspace.customEndpoint; key = workspace.customKey ?? ""; defaults = workspace.defaultInstructions }
        .task { await workspace.refreshModels(); await workspace.refreshLoaded() }
    }

    @ViewBuilder private var general: some View {
            group("Appearance") { DotPicker([("system", "Match Mac"), ("light", "Light"), ("dark", "Dark")], selection: $theme, size: 12) }
            group("On this Mac") {
                toggle("Ask from anywhere", "Puts Relay in the menu bar. Press ⌃⌥R in any app to ask a question.", $quickAsk).onChange(of: quickAsk) { QuickAsk.shared.apply() }
                toggle("Notify me", "When an answer is ready or an agent needs your OK, and you’re in another app.", $alerts)
                toggle("Open at login", "", .init(get: { login }, set: { on in
                    do { try LoginItem.set(on) } catch { workspace.problem = "macOS didn’t allow that: \(error.localizedDescription)" }
                    login = LoginItem.on
                }))
            }
            group("Instructions for every new chat") {
                TextEditor(text: $defaults).font(Theme.sans(13)).scrollContentBackground(.hidden).padding(.horizontal, 5).padding(.vertical, 9).frame(height: 84)
                    .background(alignment: .topLeading) { if defaults.isEmpty { Text("Answer in French. Keep it short.").font(Theme.sans(13)).foregroundStyle(Theme.t3.opacity(0.75)).padding(.horizontal, 10).padding(.vertical, 9) } }
                    .background(Theme.box, in: .rect(cornerRadius: 8)).overlay { RoundedRectangle(cornerRadius: 8).stroke(Theme.line) }.tint(Theme.acc).accessibilityLabel("Instructions for every new chat")
                    .onChange(of: defaults) { workspace.defaultInstructions = defaults }
                note("You can still change them for one chat.")
            }
            group("Chat memory") {
                Stepper("Keep up to \(workspace.contextTurns) recent messages word for word", value: .init(get: { workspace.contextTurns }, set: { workspace.contextTurns = $0 }), in: 2...200, step: 2).font(Theme.sans(13))
                note("A chat is sent whole until it nears what the model can hold. Then everything older than these messages is summarised. You can read the summary in the chat.")
            }
    }

    @ViewBuilder private var models: some View {
            group("Get a model") {
                if workspace.endpoints.contains(.ollama) {
                    HStack(spacing: 10) {
                        field("", "qwen3:8b", $newModel).onSubmit(pull)
                        Button("Download", action: pull).buttonStyle(SolidButton(primary: false)).disabled(newModel.isEmpty)
                    }
                    ForEach(workspace.pulls.sorted { $0.key < $1.key }, id: \.key) { n, p in HStack { Text(n).font(Theme.mono(11)); ProgressView(value: p).tint(Theme.acc); Text("\(Int(p * 100))%").font(Theme.mono(11)); Button("cancel") { workspace.cancelPull(n) }.buttonStyle(.plain).font(Theme.mono(10.5)).foregroundStyle(Theme.t3) } }
                    note("Any name from ollama.com/library. Models that support tools work in Code mode.")
                    VStack(spacing: 0) {
                        ForEach(workspace.chatModels.filter { $0.ref.provider == Endpoint.ollama.id }) { m in
                            let loaded = workspace.loadedModels?.contains { $0.name == m.ref.id } == true
                            Row(name: m.name, detail: m.detail + (loaded ? ", in memory" : ""), dot: loaded ? Theme.acc : Theme.line) {
                                HStack(spacing: 10) {
                                    if loaded { Button("Free memory") { Task { await workspace.unloadModel(m.ref.id) } }.buttonStyle(SolidButton(primary: false)) }
                                    Button { removing = m } label: { Image(systemName: "trash") }.buttonStyle(.plain).foregroundStyle(Theme.t3).accessibilityLabel("Delete \(m.name)")
                                }
                            }
                        }
                    }
                    .confirmationDialog("Delete \(removing?.name ?? "")?", isPresented: .init(get: { removing != nil }, set: { if !$0 { removing = nil } }), presenting: removing) { m in
                        Button("Delete", role: .destructive) { Task { await workspace.removeModel(m.ref.id) } }
                    } message: { _ in Text("This removes the model from this Mac. Other apps that use Ollama lose it too, and you’d have to download it again.") }
                } else { note("Start Ollama to download models from here.") }
            }
            group("Your own endpoint") {
                field("Name", "My server", $name); field("Address", "https://api.example.com/v1", $base); field("Key", "Only if it needs one", $key, secret: true)
                HStack {
                    Button("Save and connect", action: connect).buttonStyle(SolidButton(primary: false)).disabled(saving || engine.isBusy()).help(engine.isBusy() ? "Wait for the agent to finish. This restarts the engine." : "")
                    Text(status).font(Theme.sans(12)).foregroundStyle(Theme.t2)
                }.padding(.top, 2)
                note("Works with any OpenAI-compatible server. The key is kept in your Mac’s Keychain.")
            }
    }

    @ViewBuilder private var code: some View {
            group("What it may use") {
                option("Let the agent use a browser", "It opens beside the conversation, apart from Safari and what you’re signed in to there. Sites it starts on this Mac open by themselves. It asks before going to a site, clicking or typing.", \.usesBrowser)
                option("Allow OpenCode’s hosted models", "Your prompts and code would leave this Mac when you pick one.", \.hostedModels)
                option("Trust config files inside projects", "Lets a folder’s own OpenCode config load plugins, which can run code. Leave off for projects you didn’t write.", \.projectConfig)
            }
    }
    private func pull() { workspace.pull(newModel); newModel = "" }
    private func connect() {
        saving = true; status = "Connecting"
        Task {
            await workspace.setCustomEndpoint(name: name, base: base, key: key)
            let n = workspace.chatModels.filter { $0.ref.provider == "custom" }.count
            status = base.isEmpty ? "Removed." : workspace.endpoints.contains { $0.kind == .custom } ? "Connected. \(n) models." : "No answer. Check the address and key."
            saving = false
        }
    }
    private func group(_ title: String, @ViewBuilder _ c: () -> some View) -> some View { VStack(alignment: .leading, spacing: 10) { Eyebrow(title); c() } }
    private func note(_ s: String) -> some View { Text(s).font(Theme.sans(12)).foregroundStyle(Theme.t3).fixedSize(horizontal: false, vertical: true) }
    /// The example is fainter than anything typed, so an empty field never looks filled in.
    private func field(_ label: String, _ example: String, _ t: Binding<String>, secret: Bool = false) -> some View {
        HStack(spacing: 10) {
            if !label.isEmpty { Text(label).font(Theme.sans(13)).foregroundStyle(Theme.t2).frame(width: 62, alignment: .leading).accessibilityHidden(true) }
            Group { if secret { SecureField("", text: t) } else { TextField("", text: t) } }
                .textFieldStyle(.plain).font(Theme.mono(12.5)).hint(example, Theme.mono(12.5), shown: t.wrappedValue.isEmpty).tint(Theme.acc).accessibilityLabel(label.isEmpty ? "Model to download" : label)
                .padding(.horizontal, 10).frame(height: 32).background(Theme.box, in: .rect(cornerRadius: 8)).overlay { RoundedRectangle(cornerRadius: 8).stroke(Theme.line) }
        }
    }
    private func toggle(_ title: String, _ detail: String, _ on: Binding<Bool>) -> some View {
        Toggle(isOn: on) {
            VStack(alignment: .leading, spacing: 3) { Text(title).font(Theme.sans(13.5, .medium)); if !detail.isEmpty { Text(detail).font(Theme.sans(12)).foregroundStyle(Theme.t2).fixedSize(horizontal: false, vertical: true) } }
                .frame(maxWidth: .infinity, alignment: .leading)
        }.toggleStyle(.switch).tint(Theme.acc)
    }
    private func option(_ title: String, _ detail: String, _ path: WritableKeyPath<EngineOptions, Bool>) -> some View {
        Toggle(isOn: .init(get: { engine.options[keyPath: path] }, set: { engine.options[keyPath: path] = $0; Task { await engine.restart() } })) {
            VStack(alignment: .leading, spacing: 3) { Text(title).font(Theme.sans(13.5, .medium)); Text(detail).font(Theme.sans(12)).foregroundStyle(Theme.t2).fixedSize(horizontal: false, vertical: true) }
                .frame(maxWidth: .infinity, alignment: .leading)
        }.toggleStyle(.switch).tint(Theme.acc).disabled(engine.isBusy())
    }
}

struct PhonesView: View {
    @Environment(LinkServer.self) private var phones
    var body: some View {
        SheetFrame(title: "Phone", subtitle: "See your chats and agents from your iPhone, and approve what they do.", width: 480) {
            if let code = phones.pairing {
                VStack(spacing: 14) {
                    if let i = qr(code.url) {
                        Image(nsImage: i).interpolation(.none).resizable().frame(width: 240, height: 240).padding(14).background(.white, in: .rect(cornerRadius: 12)).accessibilityLabel("Pairing code")
                    }
                    Text("Open Relay on your iPhone and scan this.").font(Theme.sans(14, .medium))
                    Text("Works once, until \(phones.pairingEnds?.formatted(date: .omitted, time: .shortened) ?? ""). Anyone who scans it can control Relay on this Mac, so don’t share it.")
                        .font(Theme.sans(12)).foregroundStyle(Theme.t2).multilineTextAlignment(.center)
                    HStack {
                        Button("Copy code") { copyText(code.url) }.buttonStyle(SolidButton(primary: false))
                        Button("Cancel") { phones.endPairing() }.buttonStyle(SolidButton(primary: false))
                    }
                }.frame(maxWidth: .infinity)
            } else {
                Button("Pair a phone") { phones.beginPairing() }.buttonStyle(SolidButton())
            }
            if let p = phones.problem { Text(p).font(Theme.sans(12)).foregroundStyle(Theme.fail) }
            if !phones.devices.isEmpty {
                VStack(alignment: .leading, spacing: 0) {
                    Eyebrow("Paired").padding(.bottom, 4)
                    ForEach(phones.devices) { d in
                        let on = phones.connected.contains(d.id)
                        Row(name: d.name, detail: on ? "Connected" : d.lastSeen.map { "Last seen " + $0.formatted(.relative(presentation: .named)) } ?? "", dot: on ? Theme.acc : Theme.t3) {
                            Button("Remove") { phones.remove(d.id) }.buttonStyle(SolidButton(primary: false))
                        }
                    }
                }
            }
            Text("The link is encrypted and goes straight between your devices, with no server in between. Away from home, it works over a private network such as Tailscale.").font(Theme.sans(12)).foregroundStyle(Theme.t3)
        }
        .onDisappear { phones.endPairing() }
    }
    private func qr(_ s: String) -> NSImage? {
        let f = CIFilter.qrCodeGenerator(); f.message = Data(s.utf8); f.correctionLevel = "L"
        guard let o = f.outputImage, let c = CIContext().createCGImage(o, from: o.extent) else { return nil }
        return NSImage(cgImage: c, size: .init(width: c.width, height: c.height))
    }
}
