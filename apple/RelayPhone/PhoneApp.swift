import RelayCore
import RelayUI
import Security
import SwiftUI

@main
struct PhoneApp: App {
    @State private var link = PhoneLink(deviceName: UIDevice.current.name, onNewCode: PairingStore.write)
    @State private var store: LocalStore
    /// Decided once, so connecting something halfway through doesn't end it.
    @State private var introducing: Bool
    @Environment(\.scenePhase) private var phase
    @AppStorage("theme") private var theme = "system"
    @AppStorage("welcomed") private var welcomed = false
    @AppStorage("mode") private var mode = Mode.chat
    @AppStorage("codeSize") private var codeSize = 12.0
    @AppStorage("codeWraps") private var codeWraps = false
    @State private var offered: PairingCode?
    @State private var textSize = PhoneApp.textSize()
    @State private var grace = UIBackgroundTaskIdentifier.invalid

    init() {
        let s = LocalStore(home: .applicationSupportDirectory.appending(path: "Relay"), documents: .documentsDirectory, secrets: .init(read: PhoneKeychain.read, write: PhoneKeychain.write))
        _store = State(initialValue: s)
        _introducing = State(initialValue: !UserDefaults.standard.bool(forKey: "welcomed") && s.settings.servers.isEmpty && s.conversations.isEmpty && PairingStore.read() == nil)
    }

    /// Follows the text size set in iOS, up to where rows would no longer fit.
    private static func textSize() -> CGFloat { min(1.35, max(0.85, UIFontMetrics.default.scaledValue(for: 100) / 100)) }

    var body: some Scene {
        let _ = Theme.scale = textSize
        WindowGroup {
            Group {
                if introducing { IntroView { m in if let m { mode = m }; welcomed = true; withAnimation(.easeInOut(duration: 0.35)) { introducing = false } } } else { HomeView().transition(.opacity) }
            }
                .id(textSize).onReceive(NotificationCenter.default.publisher(for: UIContentSizeCategory.didChangeNotification)) { _ in textSize = Self.textSize() }
                .environment(link).environment(store)
                .environment(\.codeStyle, CodeStyle(size: codeSize, wraps: codeWraps, compact: true))
                .tint(Theme.acc).foregroundStyle(Theme.t1)
                .preferredColorScheme(theme == "light" ? .light : theme == "dark" ? .dark : nil)
                .task { if link.code == nil, let c = PairingStore.read() { link.connect(c) } }
                .task { await store.refresh() }
                .onOpenURL { if link.code == nil, let c = PairingCode(url: $0.absoluteString) { offered = c } }
                .alert("Pair with \(offered?.macName ?? "this Mac")?", isPresented: .init(get: { offered != nil }, set: { if !$0 { offered = nil } }), presenting: offered) { c in
                    Button("Pair") { PairingStore.write(c); link.connect(c) }
                    Button("Cancel", role: .cancel) {}
                } message: { _ in Text("Only continue if you’re looking at this code on your own Mac.") }
                .alert("That didn’t work", isPresented: .init(get: { link.failure != nil && !introducing }, set: { if !$0 { link.failure = nil } })) {} message: { Text(link.failure ?? "") }
                .background { Color.clear.alert("Relay", isPresented: .init(get: { store.problem != nil }, set: { if !$0 { store.problem = nil } })) {} message: { Text(store.problem ?? "") } }
        }
        .onChange(of: phase) { _, p in
            if p == .active { link.resume(); endGrace(); Task { await store.refresh() } } else if p == .background {
                link.disconnect(); store.saveRunning()
                // Lets a reply that is still being written finish, for as long as iOS allows.
                if store.isRunning, grace == .invalid { grace = UIApplication.shared.beginBackgroundTask { store.saveRunning(); endGrace() } }
            }
        }
        .onChange(of: store.isRunning) { _, on in if !on { endGrace() } }
    }
    private func endGrace() { if grace != .invalid { UIApplication.shared.endBackgroundTask(grace); grace = .invalid } }
}

/// Secrets stay in the Keychain, only on this phone.
enum PhoneKeychain {
    private static func query(_ name: String) -> [CFString: Any] {
        [kSecClass: kSecClassGenericPassword, kSecAttrService: "com.sentinalresearch.relay.phone", kSecAttrAccount: name]
    }
    static func data(_ name: String) -> Data? {
        var out: CFTypeRef?
        return SecItemCopyMatching(query(name).merging([kSecReturnData: true]) { $1 } as CFDictionary, &out) == errSecSuccess ? out as? Data : nil
    }
    static func set(_ d: Data?, _ name: String) {
        SecItemDelete(query(name) as CFDictionary)
        if let d { SecItemAdd(query(name).merging([kSecValueData: d, kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly]) { $1 } as CFDictionary, nil) }
    }
    static func read(_ name: String) -> String? { data(name).flatMap { String(data: $0, encoding: .utf8) } }
    static func write(_ s: String?, _ name: String) { set(s.map { Data($0.utf8) }, name) }
}
enum PairingStore {
    static func read() -> PairingCode? { PhoneKeychain.data("pairing").flatMap { try? JSONDecoder().decode(PairingCode.self, from: $0) } }
    static func write(_ c: PairingCode?) { PhoneKeychain.set(c.flatMap { try? JSONEncoder().encode($0) }, "pairing") }
}
