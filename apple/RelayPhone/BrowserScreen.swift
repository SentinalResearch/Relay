import RelayCore
import RelayUI
import SwiftUI

/// The page the agent is using, small, by the message box. Opens the browser.
struct BrowserCard: View {
    var page: PageState, frame: Data?
    var open: () -> Void
    @State private var image: UIImage?
    var body: some View {
        Button(action: open) {
            HStack(spacing: 12) {
                Color.white.overlay(alignment: .top) { if let image { Image(uiImage: image).resizable().aspectRatio(contentMode: .fill) } }
                    .frame(width: 62, height: 84).clipShape(.rect(cornerRadius: 8)).overlay { RoundedRectangle(cornerRadius: 8).stroke(Theme.line) }
                VStack(alignment: .leading, spacing: 4) {
                    Text(page.words).font(Theme.sans(16, .semibold)).lineLimit(1)
                    Text(page.brief).font(Theme.mono(13)).foregroundStyle(Theme.t2).lineLimit(1)
                    FlowLine(moving: page.doing != nil && !page.held).frame(width: 44, height: 8)
                }
                Spacer(minLength: 0)
                Image(systemName: "chevron.up").font(.system(size: 14, weight: .semibold)).foregroundStyle(Theme.t2).padding(.trailing, 6)
            }
            .padding(10).background(Theme.panel, in: .rect(cornerRadius: 18)).overlay { RoundedRectangle(cornerRadius: 18).stroke(Theme.line) }.contentShape(Rectangle())
        }
        .buttonStyle(.plain).padding(.horizontal, 10)
        .onChange(of: frame, initial: true) { _, d in image = d.flatMap(UIImage.init(data:)) }
        .accessibilityElement(children: .ignore).accessibilityLabel("Browser. \(page.words), \(page.brief)").accessibilityHint("Opens the page").accessibilityAddTraits(.isButton)
    }
}

extension PageState {
    /// Shorter. Anything on the web that isn't secure keeps its "http" in sight.
    var brief: String {
        guard let u = URL(string: address), let h = u.host() else { return address }
        let near = h == "localhost" || h.hasSuffix(".local") || h.hasSuffix(".localhost") || !h.contains(".") || h.allSatisfy { $0.isNumber || $0 == "." }
        var s = address.hasPrefix("https://") ? String(address.dropFirst(8)) : near && address.hasPrefix("http://") ? String(address.dropFirst(7)) : address
        if s.hasSuffix("/"), s.firstIndex(of: "/") == s.index(before: s.endIndex) { s.removeLast() }
        return s
    }
    /// "Typing in text box “Email”" is "Typing in Email" here.
    private static func short(_ s: String) -> String {
        guard s.hasSuffix("”"), let q = s.firstIndex(of: "“"), let verb = ["Typing in ", "Clicking "].first(where: s.hasPrefix) else { return s }
        return verb + s[s.index(after: q)...].dropLast()
    }
    /// What is going on, in a few words.
    var words: String { held ? mine ? "You have the browser" : "In use on your Mac" : problem != nil ? "Didn’t open" : doing.map(Self.short) ?? (title.isEmpty ? address.isEmpty ? "Nothing open yet" : brief : title) }
}

/// The Mac's browser on the whole screen: watched while the agent uses it, used when it is the person's turn.
struct BrowserScreen: View {
    @Environment(PhoneLink.self) private var link
    @Environment(\.dismiss) private var dismiss
    @Environment(\.displayScale) private var scale
    @Environment(\.verticalSizeClass) private var height
    var id: String
    @State private var typed = ""
    @State private var typing = false
    @State private var said: String?
    @State private var room = CGSize.zero
    /// The field the keyboard was put away from, so it doesn't come straight back.
    @State private var closed: PageField?
    /// A choice was made, so its list is out of the way until the menu is tapped again.
    @State private var chosen = false
    @FocusState private var addressing: Bool

    private var page: PageState { link.page ?? PageState() }
    private var running: Bool { link.conversation?.running == true }
    private var approval: ApprovalRequest? { link.state.approvals.first { $0.threadID == id } }

    var body: some View {
        VStack(spacing: 0) {
            top
            surface.frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.panel).clipped()
                .onGeometryChange(for: CGSize.self) { $0.size } action: { s in
                    // Only turning the phone is a reason to lay the page out again, not the keyboard or a taller bar.
                    if s.width != room.width { room = s; look() }
                }
            Rectangle().fill(Theme.line).frame(height: 1)
            bottom
        }
        .background(Theme.bg).foregroundStyle(Theme.t1).tint(Theme.acc)
        .onAppear { look() }
        .onChange(of: page.field) { old, new in follow(old, new) }
        .onChange(of: page.open) { _, on in if !on { typing = false; addressing = false } }
        .onChange(of: link.failure) { _, f in if let f { say(f); link.failure = nil } }
        .onChange(of: link.gone.contains(id)) { _, gone in if gone { dismiss() } }
        .alert(page.asking?.site ?? "", isPresented: .constant(page.asking != nil), presenting: page.asking) { q in
            Button("OK") { link.act(.reply(q.id, true)) }
            if q.canRefuse { Button("Cancel", role: .cancel) { link.act(.reply(q.id, false)) } }
        } message: { Text($0.text) }
    }

    /// Tells the Mac how much of the page fits here.
    private func look() {
        guard room.width > 0, room.height > 0 else { return }
        link.watch(.init(full: true, width: room.width * scale, tall: room.height / room.width))
    }
    private func follow(_ old: PageField?, _ new: PageField?) {
        guard let new, new.kind != "select" else { typing = false; closed = nil; return }
        if old?.kind == new.kind, let a = old?.area, abs(a.x - new.area.x) < 0.01, a.width == new.area.width, typing || closed != nil { return }
        closed = nil; typing = true
    }
    private func touch(_ a: PageAct) {
        link.act(a)
        // By then the Mac has said whether it is still the same menu.
        if chosen, case .tap = a { Task { try? await Task.sleep(for: .milliseconds(300)); chosen = false } }
    }
    private func say(_ s: String) {
        withAnimation(.snappy(duration: 0.2)) { said = s }; AccessibilityNotification.Announcement(s).post()
        Task { try? await Task.sleep(for: .seconds(4)); if said == s { withAnimation { said = nil } } }
    }

    private func icon(_ name: String, _ label: String, size: CGFloat = 18, _ act: @escaping () -> Void) -> some View {
        Button(action: act) { Image(systemName: name).font(.system(size: size, weight: .medium)).frame(width: 44, height: 44).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel(label)
    }

    private var top: some View {
        HStack(spacing: 2) {
            icon("chevron.down", "Close the browser") { dismiss() }
            HStack(spacing: 0) {
                if addressing || page.address.isEmpty && page.open {
                    TextField("localhost:3000", text: $typed).focused($addressing).keyboardType(.URL).textInputAutocapitalization(.never).autocorrectionDisabled().submitLabel(.go)
                        .onSubmit { if !typed.isEmpty { link.act(.go(typed)) } }.accessibilityLabel("Address")
                } else {
                    Button { typed = page.address; addressing = true } label: { Text(page.brief.isEmpty ? "No page open" : page.brief).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading).contentShape(Rectangle()) }
                        .buttonStyle(.plain).allowsHitTesting(page.open).accessibilityLabel("Address, \(page.brief)").accessibilityHint(page.open ? "Opens another page" : "")
                }
                if !addressing, !page.address.isEmpty {
                    if page.loading { ProgressView().controlSize(.small).frame(width: 40, height: 40) } else { icon("arrow.clockwise", "Reload", size: 14) { link.act(.reload) }.frame(width: 40, height: 40) }
                }
            }
            .font(Theme.mono(14)).padding(.leading, 14).frame(height: 40).background(Theme.box, in: .capsule).overlay { Capsule().stroke(addressing ? Theme.acc : Theme.line) }
            let phone = page.size != "desktop"
            icon(phone ? "iphone" : "desktopcomputer", phone ? "As wide as a phone" : "As wide as a desktop") { link.act(.size(phone ? "desktop" : "phone")) }.accessibilityHint("Changes how wide the page is")
        }
        .padding(.horizontal, 6).padding(.vertical, height == .compact ? 0 : 6)
    }

    @ViewBuilder private var surface: some View {
        if link.status != .connected { note(nil, { if case .offline(let s) = link.status { s } else { "Connecting to your Mac" } }()) }
        else if let p = page.problem {
            VStack(spacing: 14) {
                Text(p).font(Theme.sans(16)).multilineTextAlignment(.center)
                if !page.address.isEmpty { Button("Try again") { link.act(.reload) }.buttonStyle(SolidButton(primary: false, height: 44)) }
            }.padding(24).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
        else if page.address.isEmpty { if link.page == nil { ProgressView() } else { note("Nothing open yet", page.open ? "Type an address above, or ask the agent to check its work in the browser." : "The agent hasn’t opened a page.") } }
        else {
            ZStack(alignment: .bottom) {
                PageSurface(frame: link.frame, page: page, act: touch)
                if link.frame == nil { ProgressView().frame(maxHeight: .infinity) }
                if page.open, !chosen, let f = page.field, f.kind == "select" { choices(f) }
                if let said { Text(said).font(Theme.sans(14)).padding(.horizontal, 14).padding(.vertical, 10).background(Theme.bg, in: .rect(cornerRadius: 12)).overlay { RoundedRectangle(cornerRadius: 12).stroke(Theme.line) }.padding(12).transition(.opacity) }
            }
            .background { KeyTaker(on: $typing, field: page.field) { link.act($0) } closed: { closed = page.field }.frame(width: 1, height: 1).opacity(0.01).accessibilityHidden(true) }
        }
    }
    private func note(_ title: String?, _ text: String) -> some View {
        VStack(spacing: 8) { if let title { Text(title).font(Theme.sans(18, .semibold)) }; Text(text).font(Theme.sans(15)).foregroundStyle(Theme.t2).multilineTextAlignment(.center) }.frame(maxWidth: 300).padding(20)
    }
    /// A page's menu can't open in a picture, so its choices are listed here.
    private func choices(_ f: PageField) -> some View {
        ScrollView {
            LazyVStack(spacing: 0) {
                ForEach(Array(f.options.enumerated()), id: \.offset) { i, o in
                    Button { link.act(.choose(i)); chosen = true } label: {
                        HStack { Text(o.isEmpty ? "(empty)" : o).font(Theme.sans(16)).multilineTextAlignment(.leading); Spacer(); if i == f.picked { Image(systemName: "checkmark").foregroundStyle(Theme.acc) } }
                            .padding(.horizontal, 16).frame(minHeight: 48).overlay(alignment: .top) { if i > 0 { Rectangle().fill(Theme.line).frame(height: 1) } }.contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(i == f.picked ? .isSelected : [])
                }
            }
        }
        .scrollBounceBehavior(.basedOnSize).frame(maxHeight: min(CGFloat(f.options.count) * 49, 290))
        .background(Theme.bg, in: .rect(cornerRadius: 16)).clipShape(.rect(cornerRadius: 16)).overlay { RoundedRectangle(cornerRadius: 16).stroke(Theme.line) }.padding(12)
    }

    @ViewBuilder private var bottom: some View {
        if let a = approval, page.asking == nil {
            ApprovalCard(request: a) { link.send(.decide(a, $0)) }.padding(12)
        } else {
            VStack(alignment: .leading, spacing: 4) {
                // On its side a phone has no room for a line of its own.
                if page.mine, height != .compact { Text(running ? "You have the browser. The agent is waiting." : "You have the browser.").font(Theme.sans(14)).foregroundStyle(Theme.t2).padding(.leading, 10) }
                HStack(spacing: 4) {
                    if page.open {
                        icon("arrow.left", "Back") { link.act(.back) }.disabled(!page.canGoBack).opacity(page.canGoBack ? 1 : 0.35)
                        icon(typing ? "keyboard.chevron.compact.down" : "keyboard", typing ? "Hide the keyboard" : "Show the keyboard") { typing.toggle() }.disabled(page.address.isEmpty).opacity(page.address.isEmpty ? 0.35 : 1)
                        if page.mine { Spacer() } else { Text(page.title).font(Theme.sans(15)).foregroundStyle(Theme.t2).lineLimit(1).frame(maxWidth: .infinity, alignment: .leading) }
                    } else {
                        if running, !page.held { FlowLine(moving: true).frame(width: 44, height: 8).padding(.leading, 10) }
                        Text(page.held || page.doing != nil || !running ? page.words : "Working").font(Theme.sans(16)).lineLimit(1).truncationMode(.middle).frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 10)
                    }
                    if page.mine { pill("Hand back") { typing = false; link.act(.handBack) } } else if !page.open { pill("Take over") { link.act(.take) } }
                }
            }
            .padding(.horizontal, 6).padding(.trailing, 6).padding(.vertical, height == .compact || typing ? 4 : 10).disabled(link.status != .connected)
        }
    }
    private func pill(_ s: String, _ act: @escaping () -> Void) -> some View { Button(s, action: act).buttonStyle(PillButton()) }
}

/// The one thing to do on a screen.
struct PillButton: ButtonStyle {
    func makeBody(configuration c: Configuration) -> some View {
        c.label.font(Theme.sans(15, .semibold)).foregroundStyle(.white).lineLimit(1).fixedSize().padding(.horizontal, 18).frame(height: 44).background(Theme.acc.opacity(c.isPressed ? 0.75 : 1), in: .capsule).contentShape(Capsule())
    }
}

/// The picture of the page. One finger taps and scrolls the page itself, after any part of the picture that doesn't fit; two zoom in.
private struct PageSurface: UIViewRepresentable {
    var frame: Data?, page: PageState
    var act: (PageAct) -> Void
    func makeUIView(context _: Context) -> Surface { Surface() }
    func updateUIView(_ v: Surface, context _: Context) { v.act = act; v.show(frame, page) }

    final class Surface: UIScrollView, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        var act: (PageAct) -> Void = { _ in }
        private let picture = UIImageView(), ring = UIView(), box = UIView()
        private lazy var drag = UIPanGestureRecognizer(target: self, action: #selector(dragged))
        private var shown: Data?, page = PageState()
        private var from = CGPoint.zero, sent = CGPoint.zero, sentAt = Date.distantPast, laid = CGSize.zero
        private var seen: PageArea?, seenAt: CGFloat = 0

        init() {
            super.init(frame: .zero)
            delegate = self; minimumZoomScale = 1; maximumZoomScale = 5; bouncesZoom = true; contentInsetAdjustmentBehavior = .never
            showsVerticalScrollIndicator = false; showsHorizontalScrollIndicator = false; delaysContentTouches = false
            picture.isUserInteractionEnabled = true; picture.isAccessibilityElement = true
            ring.layer.borderWidth = 2.5; ring.layer.cornerRadius = 8; box.layer.borderWidth = 1.5; box.layer.cornerRadius = 7
            for v in [ring, box] { v.isUserInteractionEnabled = false; v.isHidden = true; picture.addSubview(v) }
            addSubview(picture)
            picture.addGestureRecognizer(UITapGestureRecognizer(target: self, action: #selector(tapped)))
            drag.maximumNumberOfTouches = 1; drag.delegate = self; picture.addGestureRecognizer(drag)
        }
        required init?(coder _: NSCoder) { nil }

        func show(_ d: Data?, _ p: PageState) {
            page = p
            // A finger that can use the page moves the page. Otherwise it moves the picture.
            panGestureRecognizer.minimumNumberOfTouches = p.open ? 2 : 1; drag.isEnabled = p.open
            if d != shown { shown = d; let i = d.flatMap(UIImage.init(data:)), new = i?.size != picture.image?.size; picture.image = i; if new { laid = .zero; setNeedsLayout() } }
            place(ring, p.pointer, 4); place(box, p.pointer == nil && p.field?.kind != "select" ? p.field?.area : nil, 2)
            reveal()
            picture.accessibilityLabel = "The page, \(p.title.isEmpty ? p.brief : p.title)"; picture.accessibilityTraits = .image
        }
        private func place(_ v: UIView, _ a: PageArea?, _ gap: CGFloat) {
            v.layer.borderColor = UIColor(Theme.acc).resolvedColor(with: traitCollection).cgColor
            v.isHidden = a == nil
            guard let a else { return }
            let s = picture.bounds.size
            v.frame = CGRect(x: a.x * s.width, y: a.y * s.height, width: a.width * s.width, height: a.height * s.height).insetBy(dx: -gap, dy: -gap)
        }
        override func layoutSubviews() {
            super.layoutSubviews()
            guard bounds.size != laid, bounds.width > 0, let i = picture.image?.size, i.width > 0 else { return }
            laid = bounds.size; zoomScale = 1; seen = nil
            // As wide as the screen, except that a phone's page on a wide one would be all giant letters.
            let k = (page.size == "desktop" ? bounds.width : min(bounds.width, 520)) / i.width
            let was = contentOffset.y
            picture.frame = .init(x: 0, y: 0, width: i.width * k, height: i.height * k); contentSize = picture.frame.size; centre()
            contentOffset = .init(x: -contentInset.left, y: min(max(0, was), lowest)); show(shown, page); reveal()
        }
        private var lowest: CGFloat { max(0, contentSize.height - bounds.height) }
        /// Keeps what is being typed into, or about to be used, clear of the keyboard and the edge.
        private func reveal() {
            guard laid != .zero, let a = page.pointer ?? page.field?.area, a != seen || bounds.height != seenAt else { return }
            seen = a; seenAt = bounds.height
            let top = a.y * contentSize.height, end = (a.y + a.height) * contentSize.height
            guard top < contentOffset.y + 8 || end > contentOffset.y + bounds.height - 8 else { return }
            setContentOffset(.init(x: contentOffset.x, y: min(max(0, (top + end - bounds.height) / 2), lowest)), animated: window != nil)
        }
        func viewForZooming(in _: UIScrollView) -> UIView? { picture }
        func scrollViewDidZoom(_: UIScrollView) { centre() }
        /// Level with the top, where a page begins, and in the middle from side to side.
        private func centre() { contentInset = .init(top: 0, left: max(0, (bounds.width - contentSize.width) / 2), bottom: 0, right: 0) }

        private func share(_ p: CGPoint) -> CGPoint { .init(x: min(1, max(0, p.x / picture.bounds.width)), y: min(1, max(0, p.y / picture.bounds.height))) }
        @objc private func tapped(_ g: UITapGestureRecognizer) {
            guard page.open, picture.image != nil else { return }
            let p = g.location(in: picture), s = share(p)
            // The page answers a moment later, so say that the finger was felt.
            let dot = UIView(frame: .init(x: p.x - 16, y: p.y - 16, width: 32, height: 32)); dot.layer.cornerRadius = 16; dot.backgroundColor = UIColor(Theme.acc).withAlphaComponent(0.3); dot.isUserInteractionEnabled = false
            picture.addSubview(dot); UIView.animate(withDuration: 0.35, animations: { dot.alpha = 0 }) { _ in dot.removeFromSuperview() }
            act(.tap(x: s.x, y: s.y))
        }
        @objc private func dragged(_ g: UIPanGestureRecognizer) {
            guard picture.image != nil else { return }
            let t = g.translation(in: picture), size = picture.bounds.size
            func go(_ d: CGPoint, glides: Bool) {
                // First the part of the picture that is out of sight, then the page.
                let k = zoomScale, x = min(max(-contentInset.left, contentOffset.x - d.x * k), max(-contentInset.left, contentSize.width - bounds.width)), y = min(max(0, contentOffset.y - d.y * k), lowest)
                let left = CGPoint(x: d.x + (x - contentOffset.x) / k, y: d.y + (y - contentOffset.y) / k)
                if x != contentOffset.x || y != contentOffset.y { setContentOffset(.init(x: x, y: y), animated: glides) }
                guard abs(left.x) > 0.5 || abs(left.y) > 0.5 else { return }
                move(left, glides)
            }
            func move(_ d: CGPoint, _ glides: Bool) { let s = share(from); act(.scroll(x: s.x, y: s.y, across: -d.x / size.width, down: -d.y / size.height, glides: glides)) }
            switch g.state {
            case .began: from = g.location(in: picture); sent = .zero; sentAt = .distantPast; fallthrough
            case .changed:
                guard Date().timeIntervalSince(sentAt) > 0.035 else { return }
                go(.init(x: t.x - sent.x, y: t.y - sent.y), glides: false); sent = t; sentAt = Date()
            case .ended:
                let v = g.velocity(in: picture), fast = max(abs(v.x), abs(v.y)) > 250
                go(.init(x: t.x - sent.x + (fast ? v.x * 0.3 : 0), y: t.y - sent.y + (fast ? v.y * 0.3 : 0)), glides: fast)
            default: break
            }
        }
    }
}

/// Brings up the keyboard and passes on what is typed, letter by letter. Nothing of it is kept.
private struct KeyTaker: UIViewRepresentable {
    @Binding var on: Bool
    var field: PageField?
    var act: (PageAct) -> Void
    var closed: () -> Void
    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context c: Context) -> Field {
        let f = Field(); f.delegate = c.coordinator; f.addTarget(c.coordinator, action: #selector(Coordinator.changed), for: .editingChanged)
        // Whatever the phone would put right by itself, the page didn't ask for.
        f.autocorrectionType = .no; f.autocapitalizationType = .none; f.smartQuotesType = .no; f.smartDashesType = .no; f.smartInsertDeleteType = .no; f.spellCheckingType = .no
        return f
    }
    func updateUIView(_ f: Field, context c: Context) {
        c.coordinator.parent = self; f.erase = { act(.erase(1)) }
        let kind = field?.kind ?? "text", type: UIKeyboardType = switch kind { case "email": .emailAddress; case "url": .URL; case "tel": .phonePad; case "number": .decimalPad; default: .default }
        if c.coordinator.kind != kind {
            c.coordinator.kind = kind; f.keyboardType = type; f.isSecureTextEntry = kind == "password"; f.returnKeyType = field?.hasLines == true ? .default : .go
            f.text = ""; c.coordinator.was = ""; f.reloadInputViews()
        }
        // Changing who has the keyboard while the screen is being drawn upsets it.
        if on != f.isFirstResponder { let on = on; Task { if on { f.becomeFirstResponder() } else { f.resignFirstResponder() } } }
    }
    final class Field: UITextField {
        var erase: () -> Void = {}
        override func deleteBackward() { if text?.isEmpty != false { erase() } else { super.deleteBackward() } }
    }
    @MainActor final class Coordinator: NSObject, UITextFieldDelegate {
        var parent: KeyTaker?, was = "", kind = ""
        /// Sends the difference. Letters still being put together, as in Japanese, wait until they are done.
        @objc func changed(_ f: UITextField) {
            guard f.markedTextRange == nil else { return }
            let new = f.text ?? "", same = zip(was, new).prefix { $0 == $1 }.count, gone = was.count - same, added = String(new.dropFirst(same))
            was = new
            if gone > 0 { parent?.act(.erase(gone)) }
            if !added.isEmpty { parent?.act(.write(added)) }
        }
        func textFieldShouldReturn(_ f: UITextField) -> Bool { f.text = ""; was = ""; parent?.act(.enter); return false }
        func textFieldDidBeginEditing(_ f: UITextField) { f.text = ""; was = "" }
        func textFieldDidEndEditing(_ f: UITextField) { f.text = ""; was = ""; if parent?.on == true { parent?.closed(); parent?.on = false } }
    }
}
