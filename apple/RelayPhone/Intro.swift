import AVFoundation
import RelayCore
import RelayUI
import SwiftUI

/// First launch: choose who answers, connect it, and see a real answer before the first chat.
struct IntroView: View {
    /// What to open afterwards. Nil leaves that as it is.
    var done: (Mode?) -> Void
    private enum Step: Hashable { case welcome, choose, mac, server, check }
    private enum Way: Hashable { case phone, mac, server }

    @Environment(PhoneLink.self) private var link
    @Environment(LocalStore.self) private var store
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.scenePhase) private var phase
    @State private var step = Step.welcome
    @State private var forward = true
    @State private var ways: Set<Way> = OnDeviceModel.state == .ready ? [.phone] : []
    private var steps: [Step] { [.choose] + (ways.contains(.mac) ? [.mac] : []) + (ways.contains(.server) ? [.server] : []) + [.check] }

    var body: some View {
        ZStack {
            Group {
                switch step {
                case .welcome: Welcome { go(.choose) }
                case .choose: choose
                case .mac: page("Pair your Mac") { MacStep(next: { if step == .mac { next() } }, skip: { ways.remove(.mac); go(after: .choose) }) }
                case .server: page("Connect a model server") { ServerStep(next: { if step == .server { next() } }, skip: { ways.remove(.server); go(after: ways.contains(.mac) ? .mac : .choose) }) }
                case .check: page(nil) { CheckStep(phone: ways.contains(.phone), done: done) }
                }
            }
            .frame(maxWidth: 480, maxHeight: .infinity)
            .transition(still ? .opacity : .asymmetric(insertion: .move(edge: forward ? .trailing : .leading), removal: .move(edge: forward ? .leading : .trailing)).combined(with: .opacity))
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.bg.ignoresSafeArea())
        // A code scanned with the Camera app pairs from any step.
        .onChange(of: link.code) { _, c in if c != nil { ways.insert(.mac); if step == .welcome || step == .choose { go(.mac) } } }
    }

    private func go(_ s: Step) {
        forward = s != .welcome && (step == .welcome || (steps.firstIndex(of: s) ?? 0) >= (steps.firstIndex(of: step) ?? 0))
        withAnimation(.snappy(duration: 0.35)) { step = s }
    }
    private func next() { go(after: step) }
    private func go(after s: Step) {
        let i = steps.firstIndex(of: s) ?? 0, to = steps[min(i + 1, steps.count - 1)]
        forward = true
        withAnimation(.snappy(duration: 0.35)) { step = to }
    }
    private func back() { let i = steps.firstIndex(of: step) ?? 0; go(i == 0 ? .welcome : steps[i - 1]) }

    private func page(_ title: String?, @ViewBuilder _ content: () -> some View) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 6) {
                Button(action: back) { Image(systemName: "chevron.left").font(.system(size: 16, weight: .semibold)).frame(width: 44, height: 44, alignment: .leading).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel("Back")
                Spacer()
                Text("Step \((steps.firstIndex(of: step) ?? 0) + 1) of \(steps.count)").font(Theme.sans(13)).foregroundStyle(Theme.t3)
            }
            if let title { IntroTitle(title).padding(.top, 8) }
            content()
        }.padding(.horizontal, 24).padding(.bottom, 12)
    }

    private var choose: some View {
        // Looks again on every return: Apple Intelligence may have been switched on in the meantime.
        let ready = phase != .background && OnDeviceModel.state == .ready
        return page("What should answer you?") {
            IntroPage {
                Text("Pick any. You can add more later in Settings.").font(Theme.sans(15)).foregroundStyle(Theme.t2).padding(.top, 8).padding(.bottom, 22)
                way(.phone, "iphone", "This iPhone", ready ? "Apple on-device, ready now. Works offline" : OnDeviceModel.state.says).disabled(!ready).opacity(ready ? 1 : 0.55)
                way(.mac, "laptopcomputer", "Your Mac", "Every model there, and full code sessions")
                way(.server, "server.rack", "A model server", "Ollama, LM Studio or a web address")
            } bottom: {
                Button("Continue", action: next).buttonStyle(IntroButton()).disabled(ways.isEmpty)
                Button("Look around first") { done(nil) }.buttonStyle(IntroLink())
            }
        }
    }
    private func way(_ w: Way, _ icon: String, _ title: String, _ detail: String) -> some View {
        let on = ways.contains(w)
        return Button { if on { ways.remove(w) } else { ways.insert(w) } } label: {
            IntroRow(icon: icon, title: title, detail: detail, lit: on) {
                Image(systemName: on ? "checkmark.circle.fill" : "circle").font(.system(size: 21)).foregroundStyle(on ? Theme.acc : Theme.t3)
            }
        }.buttonStyle(.plain).padding(.bottom, 10).accessibilityAddTraits(on ? .isSelected : [])
    }
}

// MARK: Welcome

/// The app loading: the logo draws itself, lines run out of it, and the words follow.
private struct Welcome: View {
    var start: () -> Void
    @Environment(\.accessibilityReduceMotion) private var still
    @Environment(\.verticalSizeClass) private var height
    @State private var shown = 0
    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Spacer(minLength: 0)
            OpeningStream(height: height == .compact ? 90 : 260, size: height == .compact ? 48 : 76).padding(.horizontal, -24)
            Spacer(minLength: 0)
            Group {
                Headline(["Your models,", "in your hand"], size: 44)
                Text("Chat with a model on this phone, or run coding sessions on your Mac from anywhere.").font(Theme.sans(16)).lineSpacing(4).foregroundStyle(Theme.t2).fixedSize(horizontal: false, vertical: true).padding(.top, 14)
            }.opacity(shown >= 1 ? 1 : 0).offset(y: shown >= 1 ? 0 : 12)
            VStack(spacing: 0) {
                Button("Set up Relay", action: start).buttonStyle(IntroButton())
                Text("Takes about a minute").font(Theme.sans(14)).foregroundStyle(Theme.t3).frame(height: 44)
            }.padding(.top, 28).opacity(shown >= 2 ? 1 : 0)
        }
        .padding(.horizontal, 24).padding(.bottom, 12)
        .task {
            if still { shown = 2; return }
            for (wait, n) in [(1.0, 1), (0.35, 2)] {
                try? await Task.sleep(for: .seconds(wait))
                withAnimation(.easeOut(duration: 0.5)) { shown = n }
            }
        }
    }
}

// MARK: Your Mac

private struct MacStep: View {
    var next: () -> Void, skip: () -> Void
    @Environment(PhoneLink.self) private var link
    @Environment(\.openURL) private var openURL
    private enum Camera { case asking, on, refused, none }
    @State private var camera = Camera.asking
    @State private var problem = ""
    /// Why the last try failed. The link keeps trying, so its own status comes and goes.
    @State private var why = ""

    var body: some View {
        IntroPage {
            if let code = link.code {
                Group {
                    if link.status == .connected { IntroRow(icon: "laptopcomputer", title: code.macName, detail: "Connected", lit: true) { tick } }
                    else { WorkingStream("Connecting to \(code.macName)") }
                }.padding(.top, 22)
                if !why.isEmpty, link.status != .connected {
                    Text(why).font(Theme.sans(15)).foregroundStyle(Theme.fail).padding(.top, 14)
                    Text("Check that Relay is open on your Mac, and that both are on the same network or Tailscale. This keeps trying by itself.").font(Theme.sans(14)).lineSpacing(3).foregroundStyle(Theme.t2).padding(.top, 8)
                }
            } else {
                VStack(alignment: .leading, spacing: 7) { Text("1.  Open Relay on your Mac"); Text("2.  Choose Phone, then Pair a phone"); Text("3.  Point this camera at the code") }
                    .font(Theme.sans(15)).foregroundStyle(Theme.t2).padding(.top, 12)
                viewfinder.frame(maxWidth: .infinity).frame(height: 280).background(Theme.panel).clipShape(.rect(cornerRadius: 20)).padding(.top, 20)
                if !problem.isEmpty { Text(problem).font(Theme.sans(14)).foregroundStyle(Theme.fail).padding(.top, 12) }
            }
        } bottom: {
            if link.code == nil {
                Button("Paste code instead") { accept(UIPasteboard.general.string ?? "") }.buttonStyle(IntroButton(primary: false))
                Button("Skip the Mac for now", action: skip).buttonStyle(IntroLink())
            } else if link.status == .connected {
                Button("Continue", action: next).buttonStyle(IntroButton())
            } else {
                Button("Use another code") { forget() }.buttonStyle(IntroButton(primary: false))
                Button("Skip the Mac for now") { forget(); skip() }.buttonStyle(IntroLink())
            }
        }
        .task {
            if link.code != nil { return }
            guard AVCaptureDevice.default(for: .video) != nil else { camera = .none; return }
            camera = await AVCaptureDevice.requestAccess(for: .video) ? .on : .refused
        }
        .onChange(of: link.status, initial: true) { old, s in
            if case .offline(let reason) = s, reason != "Paused" { why = reason }
            // Only moves on by itself when the connection was just made here.
            if s == .connected, old != .connected { why = ""; Task { try? await Task.sleep(for: .seconds(0.9)); if link.status == .connected { next() } } }
        }
    }
    private var tick: some View { Image(systemName: "checkmark").font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.acc) }
    @ViewBuilder private var viewfinder: some View {
        switch camera {
        case .asking: ProgressView()
        case .on:
            ScannerView { accept($0) }.overlay { RoundedRectangle(cornerRadius: 22).stroke(.white, lineWidth: 3).frame(width: 170, height: 170) }
                .overlay(alignment: .bottom) { Text("Looking for the code").font(Theme.sans(13, .medium)).foregroundStyle(.white).padding(.bottom, 14) }
        case .refused:
            VStack(spacing: 12) {
                Text("Relay can’t use the camera. Allow it in Settings, or paste the code.").font(Theme.sans(15)).foregroundStyle(Theme.t2).multilineTextAlignment(.center)
                Button("Open Settings") { if let u = URL(string: UIApplication.openSettingsURLString) { openURL(u) } }.font(Theme.sans(15, .semibold)).foregroundStyle(Theme.acc)
            }.padding(24)
        case .none: Text("There’s no camera here. Copy the code on your Mac and paste it.").font(Theme.sans(15)).foregroundStyle(Theme.t2).multilineTextAlignment(.center).padding(24)
        }
    }
    private func accept(_ s: String) {
        guard link.code == nil else { return }
        guard let c = PairingCode(url: s) else { problem = "That isn’t a Relay pairing code."; return }
        problem = ""; why = ""; PairingStore.write(c); link.connect(c)
    }
    private func forget() { why = ""; PairingStore.write(nil); link.forget(); if camera == .asking { camera = AVCaptureDevice.default(for: .video) == nil ? .none : AVCaptureDevice.authorizationStatus(for: .video) == .authorized ? .on : .refused } }
}

// MARK: A model server

private struct ServerStep: View {
    var next: () -> Void, skip: () -> Void
    @Environment(LocalStore.self) private var store
    @State private var address = ""
    @State private var key = ""
    @State private var problem = ""
    @State private var checking = false
    var body: some View {
        let empty = address.trimmingCharacters(in: .whitespaces).isEmpty
        IntroPage {
            Text("Type the address of Ollama, LM Studio or any OpenAI-style server.").font(Theme.sans(15)).lineSpacing(3).foregroundStyle(Theme.t2).padding(.top, 8).padding(.bottom, 20)
            ForEach(store.settings.servers) { s in
                IntroRow(icon: "server.rack", title: s.name, detail: s.base, lit: true) { Image(systemName: "checkmark").font(.system(size: 15, weight: .bold)).foregroundStyle(Theme.acc) }.padding(.bottom, 10)
            }
            field { TextField("192.168.1.20 or https://…", text: $address).keyboardType(.URL).font(Theme.mono(15)).submitLabel(.go).onSubmit { if !empty { add() } } }
            field { SecureField("API key, if it needs one", text: $key).font(Theme.sans(15)) }
            if !key.isEmpty, address.hasPrefix("http://") { Text("This address isn’t encrypted. Only send a key over a network you trust.").font(Theme.sans(14)).foregroundStyle(Theme.fail).padding(.bottom, 10) }
            if checking { WorkingStream("Looking for it").padding(.vertical, 6) } else if !problem.isEmpty { Text(problem).font(Theme.sans(15)).foregroundStyle(Theme.fail).padding(.vertical, 6) }
            Text("For Ollama on a Mac, open its settings and turn on “Expose Ollama to the network”. Then type the Mac’s address here.").font(Theme.sans(13.5)).lineSpacing(3).foregroundStyle(Theme.t3).padding(.top, 8)
        } bottom: {
            if empty, !store.settings.servers.isEmpty { Button("Continue", action: next).buttonStyle(IntroButton()) }
            else { Button("Connect", action: add).buttonStyle(IntroButton()).disabled(empty || checking) }
            Button("Skip the server for now", action: skip).buttonStyle(IntroLink())
        }
    }
    private func field(@ViewBuilder _ f: () -> some View) -> some View {
        f().textInputAutocapitalization(.never).autocorrectionDisabled().padding(.horizontal, 16).frame(minHeight: 52).background(Theme.panel, in: .rect(cornerRadius: 14)).overlay { RoundedRectangle(cornerRadius: 14).stroke(Theme.line) }.padding(.bottom, 10)
    }
    private func add() {
        guard !checking else { return }
        checking = true; problem = ""
        Task {
            do { try await store.addServer(address, name: "", key: key); address = ""; key = ""; next() } catch { problem = error.localizedDescription }
            checking = false
        }
    }
}

// MARK: The check

private struct CheckStep: View {
    var phone: Bool, done: (Mode?) -> Void
    @Environment(PhoneLink.self) private var link
    @Environment(LocalStore.self) private var store
    @AppStorage("lastChat") private var lastChat = Data()
    private struct Try: Hashable { var choice: Choice?, count = 0 }
    private struct Source: Identifiable { var name: String, place: Place, models: [ModelInfo]; var id: String { place.rawValue + name } }
    @State private var attempt = Try()
    @State private var reply = ""
    @State private var problem = ""
    @State private var took: Double?
    @State private var slow = false
    /// It has started, which is enough to know that it works.
    @State private var thinking = false
    private var works: Bool { took != nil || thinking || !reply.isEmpty && problem.isEmpty }

    private var sources: [Source] {
        var out: [Source] = []
        if link.status == .connected { out.append(.init(name: link.state.macName, place: .mac, models: link.state.chatModels)) }
        for s in store.settings.servers { out.append(.init(name: s.name, place: .phone, models: store.models[s.id] ?? [])) }
        if OnDeviceModel.state == .ready { out.append(.init(name: "This iPhone", place: .phone, models: [.init(ref: OnDeviceModel.ref, name: "Apple on-device")])) }
        return out.filter { !$0.models.isEmpty }
    }
    private var best: Choice? {
        if link.status == .connected, let m = link.state.chatModel, link.state.chatModels.contains(where: { $0.ref == m }) { return .init(place: .mac, model: m) }
        return sources.first.flatMap { s in s.models.first.map { .init(place: s.place, model: $0.ref) } }
    }
    private var name: String { attempt.choice.map { c in sources.first { $0.place == c.place && $0.models.contains { $0.ref == c.model } }?.models.first { $0.ref == c.model }?.name ?? c.model.id } ?? "" }
    private var codes: Bool { link.status == .connected || store.models.values.contains { !$0.isEmpty } }

    var body: some View {
        IntroPage {
            IntroTitle(works ? "Relay is working" : problem.isEmpty && attempt.choice != nil ? "Checking it works" : "Almost there").padding(.top, 8).padding(.bottom, 20).contentTransition(.opacity)
            if phone {
                let failed = attempt.choice?.model == OnDeviceModel.ref && !problem.isEmpty
                row("iphone", "This iPhone", failed ? "Apple on-device didn’t answer" : OnDeviceModel.state == .ready ? "Apple on-device, ready" : OnDeviceModel.state.says, OnDeviceModel.state == .ready && !failed)
            }
            if let c = link.code {
                let on = link.status == .connected, n = link.state.chatModels.count
                row("laptopcomputer", c.macName, on ? "Connected, \(n) model\(n == 1 ? "" : "s")" : "Not answering. Open Relay on it", on)
            }
            ForEach(store.settings.servers) { s in
                let n = store.models[s.id]?.count ?? 0
                row("server.rack", s.name, store.problems[s.id] ?? "Connected, \(n) model\(n == 1 ? "" : "s")", n > 0)
            }
            if let c = attempt.choice { test(c) } else {
                Text("There’s no model to answer yet. Go back to connect one, or finish this later in Settings.").font(Theme.sans(15)).lineSpacing(3).foregroundStyle(Theme.t2).padding(.top, 10)
            }
        } bottom: {
            Button(works ? "Start chatting" : "Start anyway") { finish(.chat) }.buttonStyle(IntroButton(primary: works))
            if codes { Button("Start a code session") { finish(.code) }.buttonStyle(IntroLink()) }
        }
        // Stays with the first choice, even if something better connects later.
        .onChange(of: best, initial: true) { _, b in if attempt.choice == nil, let b { attempt.choice = b } }
        .task(id: attempt) { await run() }
        .task { await store.refresh() }
    }

    private func test(_ c: Choice) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            VStack(alignment: .leading, spacing: 8) {
                Text("Test message to \(name)").font(Theme.sans(13)).foregroundStyle(Theme.t3)
                if !reply.isEmpty { Text(reply).font(Theme.sans(16)).lineSpacing(3) }
                if let took { Text("Answered in \(took < 9.95 ? String(format: "%.1f", took) : String(Int(took.rounded()))) seconds").font(Theme.sans(13, .medium)).foregroundStyle(Theme.acc) }
                else if !problem.isEmpty {
                    Text(problem).font(Theme.sans(15)).foregroundStyle(Theme.fail)
                    Button("Try again") { attempt.count += 1 }.font(Theme.sans(15, .semibold)).foregroundStyle(Theme.acc).frame(minHeight: 44)
                } else {
                    WorkingStream(!reply.isEmpty ? "Writing" : thinking ? "Thinking" : "Waiting for an answer", over: Theme.panel)
                    if thinking { Text("It’s answering. This model thinks first, so replies take longer.").font(Theme.sans(13)).foregroundStyle(Theme.t3) }
                    else if slow { Text("The first answer can take a while, as the model has to load.").font(Theme.sans(13)).foregroundStyle(Theme.t3) }
                }
            }
            .padding(16).frame(maxWidth: .infinity, alignment: .leading).background(Theme.panel, in: .rect(cornerRadius: 14))
            HStack(spacing: 5) {
                Text("New chats use").foregroundStyle(Theme.t2)
                Menu {
                    ForEach(sources) { s in
                        Section(s.name) {
                            ForEach(s.models) { m in
                                let it = Choice(place: s.place, model: m.ref)
                                Button { if it != c { attempt = Try(choice: it) } } label: { if it == c { Label(m.name, systemImage: "checkmark") } else { Text(m.name) } }
                            }
                        }
                    }
                } label: { HStack(spacing: 4) { Text(name).font(Theme.sans(15, .semibold)).lineLimit(1); Image(systemName: "chevron.down").font(.system(size: 10, weight: .bold)).foregroundStyle(Theme.t3) }.frame(minHeight: 44).contentShape(Rectangle()) }
            }.font(Theme.sans(15))
        }.padding(.top, 8)
    }
    private func row(_ icon: String, _ title: String, _ detail: String, _ on: Bool) -> some View {
        IntroRow(icon: icon, title: title, detail: detail, lit: false, bad: !on) {
            Image(systemName: on ? "checkmark" : "exclamationmark").font(.system(size: 15, weight: .bold)).foregroundStyle(on ? Theme.acc : Theme.fail)
        }.padding(.bottom, 10)
    }

    private func run() async {
        guard let c = attempt.choice else { return }
        reply = ""; problem = ""; took = nil; slow = false; thinking = false
        // Settles first: this can be started twice in a row while the screen appears.
        guard (try? await Task.sleep(for: .seconds(0.3))) != nil else { return }
        let begun = Date(), late = Task { try await Task.sleep(for: .seconds(6)); slow = true }
        defer { late.cancel() }
        do {
            if c.place == .mac { try await link.tryOut(c.model) { reply = $0; thinking = $1 } } else { try await store.tryOut(c.model) { reply = $0; thinking = $1 } }
            try Task.checkCancellation()
            withAnimation(.easeOut(duration: 0.25)) { took = Date().timeIntervalSince(begun) }
        } catch { if !Task.isCancelled { reply = ""; thinking = false; problem = error.localizedDescription } }
    }
    private func finish(_ m: Mode) {
        if let c = attempt.choice, let d = try? JSONEncoder().encode(c) { lastChat = d }
        done(m)
    }
}

// MARK: Parts

private struct IntroTitle: View {
    var text: String
    init(_ text: String) { self.text = text }
    var body: some View { Text(text).font(Theme.sans(29, .bold)).kerning(-0.9).fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader) }
}

/// Scrolls when it must, with the buttons always in reach.
private struct IntroPage<Content: View, Bottom: View>: View {
    @ViewBuilder var content: Content
    @ViewBuilder var bottom: Bottom
    var body: some View {
        ScrollView { VStack(alignment: .leading, spacing: 0) { content }.frame(maxWidth: .infinity, alignment: .leading).padding(1) }
            .scrollBounceBehavior(.basedOnSize).scrollDismissesKeyboard(.interactively)
            .safeAreaInset(edge: .bottom, spacing: 0) { VStack(spacing: 0) { bottom }.padding(.top, 12).frame(maxWidth: .infinity).background(Theme.bg) }
    }
}

private struct IntroRow<Mark: View>: View {
    var icon: String, title: String, detail: String, lit: Bool, bad = false
    @ViewBuilder var mark: Mark
    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon).font(.system(size: 19)).foregroundStyle(bad ? Theme.t3 : Theme.acc).frame(width: 28)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(Theme.sans(16, .semibold)).lineLimit(1)
                Text(detail).font(Theme.sans(13)).foregroundStyle(bad ? Theme.fail : Theme.t2).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0); mark
        }
        .padding(.horizontal, 16).padding(.vertical, 14).contentShape(Rectangle())
        .overlay { RoundedRectangle(cornerRadius: 14).stroke(lit ? Theme.acc : Theme.line) }
        .accessibilityElement(children: .combine)
    }
}

private struct IntroButton: ButtonStyle {
    var primary = true
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(Theme.sans(16, .semibold)).foregroundStyle(primary ? .white : Theme.t1).frame(maxWidth: .infinity, minHeight: 52)
            .background(primary ? Theme.acc : Theme.panel, in: .rect(cornerRadius: 14)).overlay { if !primary { RoundedRectangle(cornerRadius: 14).stroke(Theme.line) } }
            .opacity(!enabled ? 0.4 : configuration.isPressed ? 0.75 : 1).contentShape(Rectangle())
    }
}
private struct IntroLink: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.font(Theme.sans(15)).foregroundStyle(Theme.t2).frame(maxWidth: .infinity, minHeight: 46).opacity(configuration.isPressed ? 0.6 : 1).contentShape(Rectangle())
    }
}

extension OnDeviceModel.State {
    var says: String {
        switch self {
        case .ready: "Ready. Works offline, best for short questions"
        case .off: "Turn on Apple Intelligence in the Settings app"
        case .loading: "iOS is still downloading it"
        case .unsupported: "Not available on this iPhone"
        }
    }
}
