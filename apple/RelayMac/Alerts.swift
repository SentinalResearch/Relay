import AppKit
import Carbon.HIToolbox
import RelayCore
import RelayHost
import ServiceManagement
import UserNotifications

/// Tells the person when Relay needs them, or has finished, while they are in another app.
@MainActor final class Alerts: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Alerts()
    static var on: Bool { UserDefaults.standard.object(forKey: "alerts") as? Bool ?? true }

    func start(_ workspace: Workspace) {
        UNUserNotificationCenter.current().delegate = self
        workspace.onNotice = { [weak self] n in self?.tell(n, workspace) }
        watch(workspace)
    }

    /// Keeps the Dock badge equal to the number of things waiting for an answer.
    private func watch(_ w: Workspace) {
        let (n, percent) = withObservationTracking { (w.approvals.count + w.questions.count, w.jobs.last { $0.progress?.fraction != nil }?.progress?.percent) } onChange: { Task { @MainActor in self.watch(w) } }
        NSApp.dockTile.badgeLabel = n > 0 ? String(n) : nil
        QuickAsk.shared.badge(n, percent)
    }

    private func tell(_ n: Workspace.Notice, _ w: Workspace) {
        guard Self.on, !NSApp.isActive else { return }
        let id: String, body: String
        switch n {
        case .needsYou(let r): id = r.threadID; body = r.headline + ": " + r.resources.joined(separator: ", ")
        case .asks(let q): id = q.threadID; body = "Has a question: " + q.title
        case .finished(let i): id = i; body = String((w.conversation(i)?.turns.last?.text ?? "").prefix(160))
        case .failed(let i): id = i; body = "Stopped with a problem."
        }
        if QuickAsk.shared.isShowing(id) { return }
        let c = UNMutableNotificationContent()
        c.title = w.conversation(id)?.title ?? "Relay"; c.body = body.isEmpty ? "Finished." : body; c.sound = .default
        c.userInfo = ["id": id]
        // One per conversation, so a long run doesn't pile up.
        let request = UNNotificationRequest(identifier: id, content: c, trigger: nil)
        Task {
            let center = UNUserNotificationCenter.current()
            if (try? await center.requestAuthorization(options: [.alert, .sound, .badge])) == true { try? await center.add(request) }
        }
    }

    nonisolated func userNotificationCenter(_: UNUserNotificationCenter, didReceive r: UNNotificationResponse) async {
        guard let id = r.notification.request.content.userInfo["id"] as? String else { return }
        await MainActor.run { AppState.shared.show(id) }
    }
}

enum LoginItem {
    static var on: Bool { SMAppService.mainApp.status == .enabled }
    static func set(_ on: Bool) throws { if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() } }
}

/// Control-Option-R from any app. Needs no special permission.
@MainActor enum HotKey {
    private static var ref: EventHotKeyRef?
    private static var installed = false
    static func set(_ on: Bool) {
        if !installed {
            installed = true
            var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
            InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in Task { @MainActor in QuickAsk.shared.toggle() }; return noErr }, 1, &spec, nil, nil)
        }
        if on, ref == nil { RegisterEventHotKey(UInt32(kVK_ANSI_R), UInt32(controlKey | optionKey), EventHotKeyID(signature: 0x524C_4159, id: 1), GetApplicationEventTarget(), 0, &ref) }
        if !on, let r = ref { UnregisterEventHotKey(r); ref = nil }
    }
}
