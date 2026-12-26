import RelayCore
import RelayUI
import SwiftUI

/// Which check's pictures to show.
struct PictureSpot: Identifiable, Hashable { var run: String, check: Int; var id: String { run } }

/// What a test run did, picture by picture.
struct PicturesScreen: View {
    @Environment(PhoneLink.self) private var link
    @Environment(\.dismiss) private var dismiss
    @Environment(\.verticalSizeClass) private var height
    var spot: PictureSpot
    @State private var check: Int
    @State private var at: Int?
    init(spot: PictureSpot) { self.spot = spot; _check = State(initialValue: spot.check) }

    private var run: CheckRun? { link.checks.first { $0.id == spot.run } }

    var body: some View {
        Group {
            if let run, run.checks.indices.contains(check) { content(run, run.checks[check]) } else {
                VStack(spacing: 14) { Text("This test run is no longer on your Mac.").font(Theme.sans(16)).foregroundStyle(Theme.t2); Button("Close") { dismiss() }.buttonStyle(SolidButton(primary: false, height: 44)) }.frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }.background(Theme.bg).foregroundStyle(Theme.t1).tint(Theme.acc)
    }

    @ViewBuilder private func content(_ run: CheckRun, _ c: Check) -> some View {
        let now = min(at ?? c.telling, max(0, c.steps.count - 1))
        VStack(spacing: 0) {
            HStack(spacing: 2) {
                Button { dismiss() } label: { Image(systemName: "chevron.down").font(.system(size: 18, weight: .medium)).frame(width: 44, height: 44).contentShape(Rectangle()) }.buttonStyle(.plain).accessibilityLabel("Close the pictures")
                Menu {
                    ForEach(Array(run.checks.enumerated()), id: \.offset) { i, k in
                        Button { at = nil; check = i } label: { if i == check { Label(k.name, systemImage: "checkmark") } else { Text(k.name) } }.disabled(k.steps.isEmpty)
                    }
                } label: {
                    VStack(alignment: .leading, spacing: 1) {
                        HStack(spacing: 5) { Text(c.name).font(Theme.sans(16, .semibold)).lineLimit(1); if run.checks.count > 1 { Image(systemName: "chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(Theme.t3) } }
                        Text("Check \(check + 1) of \(run.checks.count), on a \(c.phone ? "phone" : "desktop")").font(Theme.sans(12.5)).foregroundStyle(Theme.t3)
                    }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(run.checks.count < 2).accessibilityHint("Shows another check")
                Text(c.state == .failed ? "Failed" : c.state == .passed ? "Passed" : "Not finished").font(Theme.sans(15, .semibold)).foregroundStyle(c.state == .failed ? Theme.fail : c.state == .passed ? Theme.acc : Theme.t2).padding(.trailing, 10)
            }.padding(.horizontal, 6).padding(.vertical, height == .compact ? 0 : 6)
            if c.steps.isEmpty { Text("This one has no pictures.").font(Theme.sans(15)).foregroundStyle(Theme.t2).frame(maxWidth: .infinity, maxHeight: .infinity).background(Theme.panel) } else {
                TabView(selection: .init(get: { now }, set: { at = $0 })) {
                    ForEach(Array(c.steps.enumerated()), id: \.offset) { i, s in StepPicture(step: s, run: run.id).tag(i) }
                }.tabViewStyle(.page(indexDisplayMode: .never)).background(Theme.panel).id(check)
            }
            Rectangle().fill(Theme.line).frame(height: 1)
            facts(run, c, now)
        }
    }

    private func facts(_ run: CheckRun, _ c: Check, _ now: Int) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            if c.steps.count > 1 {
                HStack(spacing: c.steps.count > 16 ? 2 : 5) {
                    ForEach(Array(c.steps.enumerated()), id: \.offset) { i, s in
                        Capsule().fill(s.problem != nil || c.state == .failed && i == c.steps.count - 1 ? Theme.fail : Theme.t1).opacity(i <= now ? 1 : 0.22).frame(height: 3)
                    }
                }.accessibilityHidden(true)
            }
            if c.steps.indices.contains(now) {
                let s = c.steps[now]
                VStack(alignment: .leading, spacing: 3) {
                    Text(s.did).font(Theme.sans(16, .semibold)).lineLimit(height == .compact ? 1 : 3)
                    if let p = s.problem { Text(p).font(Theme.sans(14)).foregroundStyle(Theme.fail).lineLimit(3) }
                    if now == c.steps.count - 1, height != .compact {
                        if !c.expect.isEmpty { Text("Expected: \(c.expect)").font(Theme.sans(14)).foregroundStyle(Theme.t2).lineLimit(3) }
                        if let e = c.errors.first { Text("Page error: \(e)").font(Theme.sans(14)).foregroundStyle(Theme.fail).lineLimit(3) }
                    }
                }.fixedSize(horizontal: false, vertical: true)
            }
            HStack {
                Text(c.steps.isEmpty ? "" : "Step \(now + 1) of \(c.steps.count)").font(Theme.sans(14)).monospacedDigit().foregroundStyle(Theme.t2)
                Spacer()
                // Only the latest run can be fixed, and not while something is still going on.
                if run.failed > 0, run.ended, run.id == link.checks.last?.id, link.conversation?.running == false { Button("Fix this") { link.act(.fix); dismiss() }.buttonStyle(PillButton()).disabled(link.status != .connected) }
            }.frame(minHeight: 44)
        }.padding(.horizontal, 16).padding(.top, 12).padding(.bottom, height == .compact ? 2 : 8)
    }
}

private struct StepPicture: View {
    @Environment(PhoneLink.self) private var link
    var step: Check.Step, run: String
    private var data: Data? { step.picture.flatMap { link.pictures[run + "/" + $0] } }
    var body: some View {
        ZStack {
            if step.picture == nil || data?.isEmpty == true { Text("There is no picture of this step.").font(Theme.sans(15)).foregroundStyle(Theme.t2) }
            else if let data, let i = UIImage(data: data) {
                Image(uiImage: i).resizable().aspectRatio(contentMode: .fit)
                    .overlay { GeometryReader { g in if let x = step.x, let y = step.y, let w = step.width, let h = step.height {
                        RoundedRectangle(cornerRadius: 7).stroke(step.problem == nil ? Theme.acc : Theme.fail, lineWidth: 2.5).frame(width: w * g.size.width + 8, height: h * g.size.height + 8).position(x: (x + w / 2) * g.size.width, y: (y + h / 2) * g.size.height)
                    } } }.clipped()
                    .accessibilityLabel("The page. \(step.did)")
            } else { ProgressView() }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .task(id: "\(step.picture ?? "") \(link.canBrowse)") { if let n = step.picture { link.loadPicture(n, run: run) } }
    }
}
