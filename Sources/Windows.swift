// The windows: details, your models, the share card and the welcome.
import SwiftUI
import AppKit
import UniformTypeIdentifiers

enum Kind: String { case details, models, share, welcome }

@MainActor enum Windows {
    private static var open: [Kind: NSWindow] = [:]

    @ViewBuilder static func content(_ kind: Kind, _ store: Store) -> some View {
        switch kind {
        case .details: Details(store: store)
        case .models: Models(store: store)
        case .share: Share(store: store)
        case .welcome: Welcome(store: store)
        }
    }
    static func show(_ kind: Kind, _ store: Store?) {
        guard let store else { return }
        let w = open[kind] ?? {
            let w = NSWindow(contentViewController: NSHostingController(rootView: content(kind, store)))
            w.title = ["details": "Localume", "models": "Your Models", "share": "Share"][kind.rawValue] ?? ""
            w.styleMask = kind == .details ? [.titled, .closable, .miniaturizable, .resizable] : [.titled, .closable]
            w.identifier = NSUserInterfaceItemIdentifier("localume." + kind.rawValue)
            w.isReleasedWhenClosed = false
            let high = (NSScreen.main?.visibleFrame.height ?? 800) - 60
            if kind == .details { w.setContentSize(NSSize(width: 620, height: min(780, high))) }
            if kind == .models { w.setContentSize(NSSize(width: 520, height: min(520, high))) }
            w.center()
            open[kind] = w
            NotificationCenter.default.addObserver(forName: NSWindow.willCloseNotification, object: w, queue: .main) { _ in MainActor.assumeIsolated { open[kind] = nil } }
            return w
        }()
        NSApp.activate(ignoringOtherApps: true); w.makeKeyAndOrderFront(nil)
    }
    static func close(_ kind: Kind) { open[kind]?.close() }
}

/// Scrolls, except in screenshots, which can't draw that.
struct Scrolls<V: View>: View {
    @ViewBuilder var content: () -> V
    var body: some View { if rendering { content() } else { ScrollView { content() } } }
}

private func card<V: View>(_ title: String, @ViewBuilder _ v: () -> V) -> some View {
    VStack(alignment: .leading, spacing: 10) { Text(title).font(.system(size: 13, weight: .semibold)); v() }
        .padding(16).frame(maxWidth: .infinity, alignment: .leading).background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
}

private func plus(_ a: Usage, _ b: Usage) -> Usage { Usage(input: a.input + b.input, cached: a.cached + b.cached, output: a.output + b.output, cost: a.cost + b.cost) }

// MARK: - Details

/// A square for each day: the busier, the stronger.
struct YearMap: View {
    let days: [Int: Usage], weeks: Int, color: Color
    var size = 13.0, gap = 3.0, tips = true
    var body: some View {
        let cal = Calendar.current, today = cal.startOfDay(for: Date())
        let column = (cal.component(.weekday, from: today) - cal.firstWeekday + 7) % 7   // today's row
        // Steps by rank, so one huge day doesn't wash out the rest
        let ranked = days.filter { $0.key < weeks * 7 }.values.map(\.total).filter { $0 > 0 }.sorted()
        func level(_ v: Double) -> Double { v <= 0 || ranked.isEmpty ? 0 : 0.25 + 0.75 * Double((ranked.firstIndex { $0 >= v } ?? 0) * 4 / ranked.count) / 3 }
        return HStack(spacing: gap) { ForEach(0..<weeks, id: \.self) { w in
            VStack(spacing: gap) { ForEach(0..<7, id: \.self) { d in
                let ago = (weeks - 1 - w) * 7 + column - d, u = days[ago]
                RoundedRectangle(cornerRadius: size * 0.24, style: .continuous)
                    .fill(ago < 0 ? Color.clear : (u?.total ?? 0) > 0 ? color.opacity(level(u!.total)) : Color.primary.opacity(0.07))
                    .frame(width: size, height: size)
                    .help(tips && ago >= 0 ? (cal.date(byAdding: .day, value: -ago, to: today) ?? today).formatted(date: .abbreviated, time: .omitted) + ": " + short(u?.total ?? 0) + " tokens" : "")
            } }
        } }
    }
}

struct Details: View {
    @ObservedObject var store: Store
    @AppStorage("detailsPeriod") var savedPeriod = 2
    @AppStorage("detailsSide") var savedSide = 2
    var body: some View {
        let s = store.s, cloud = s.cloud, side = cloud == nil ? 0 : min(2, max(0, savedSide)), n = min(2, max(0, savedPeriod))
        let on = (side == 1 ? [] : [s.totals]) + (side == 0 ? [] : [cloud].compactMap { $0 })
        let u = on.reduce(Usage()) { plus($0, $1.usage[n]) }, days = on.reduce(into: [Int: Usage]()) { $0.merge($1.days, uniquingKeysWith: plus) }
        Scrolls { VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 10) {
                if cloud != nil { Segments(names: ["Local", "Cloud", "Both"], on: Binding(get: { side }, set: { savedSide = $0 })).frame(width: 210) }
                Spacer()
                Segments(names: ["Today", "7 Days", "All"], on: Binding(get: { n }, set: { savedPeriod = $0 })).frame(width: 210)
            }
            HStack(spacing: 14) {
                if side != 1 { stat("Saved locally", exact(s.totals.usage[n].cost + s.extra, s.money), .green) }
                if side != 0, let cloud { stat("Cloud at API prices", exact(cloud.usage[n].cost, s.money), .blue) }
                stat("Tokens", short(u.total), .primary)
                if side != 2 { stat("Days in a row", "\(streak(days))", .primary) }
            }
            card("Activity") { YearMap(days: days, weeks: 34, color: side == 1 ? .blue : .green) }
            card("Models") {
                if side != 1 { table(s.totals.models[n], .green) { s.pricedAs[$0].map { "priced as " + $0 } ?? "on this Mac" } }
                if side != 0, let cloud { table(cloud.models[n], .blue) { _ in "cloud" } }
            }
            if side != 0, let cloud, !cloud.projects[n].isEmpty { card("Projects") {
                table(cloud.projects[n], .blue) { _ in "" }
                Text("From Codex and Claude Code. Local engines don't say which project a request was for.").font(.system(size: 11)).foregroundStyle(.secondary)
            } }
            HStack {
                Text("Savings don't count the electricity your Mac used.").font(.system(size: 11)).foregroundStyle(.secondary)
                Spacer()
                Button("Your Models…") { Windows.show(.models, store) }
                Button("Export…") { export() }
                Button("Share…") { Windows.show(.share, store) }
            }
        }.padding(20) }.frame(minWidth: 620, idealWidth: 620, maxWidth: 620, minHeight: 420)
    }
    func stat(_ name: String, _ value: String, _ c: Color) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(name).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary)
            Rolling(text: value, size: 24).foregroundStyle(c)
        }.padding(14).frame(maxWidth: .infinity, alignment: .leading).background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
    @ViewBuilder func table(_ all: [String: Usage], _ color: Color, _ note: @escaping (String) -> String) -> some View {
        let list = all.sorted { ($0.value.cost, $0.value.total, $1.key) > ($1.value.cost, $1.value.total, $0.key) }.prefix(12), top = max(1, list.map(\.value.total).max() ?? 1)
        if list.isEmpty { Text("Nothing in this time").font(.system(size: 12)).foregroundStyle(.secondary) }
        ForEach(Array(list), id: \.key) { name, u in
            VStack(spacing: 4) {
                HStack(spacing: 6) {
                    Text(name).fontWeight(.medium); Text(note(name)).foregroundStyle(.secondary)
                    Spacer()
                    Text(short(u.total)).foregroundStyle(.secondary)
                    Text(u.cost > 0 ? money(u.cost, store.s.money) : "–").fontWeight(.medium).frame(width: 76, alignment: .trailing)
                }.font(.system(size: 12)).monospacedDigit().lineLimit(1)
                GeometryReader { g in Capsule().fill(color.opacity(0.75)).frame(width: max(3, g.size.width * u.total / top)) }.frame(height: 4)
            }.accessibilityElement(children: .combine)
        }
    }
    func export() {
        store.export { text in
            let p = NSSavePanel(); p.nameFieldStringValue = "Localume usage.csv"; p.allowedContentTypes = [.commaSeparatedText]
            guard p.runModal() == .OK, let url = p.url else { return }
            do { try Data(text.utf8).write(to: url, options: .atomic) } catch { say("The file couldn't be saved", error.localizedDescription) }
        }
    }
}

/// Days in a row with any use. Today only counts once there is some.
func streak(_ days: [Int: Usage]) -> Int {
    var d = (days[0]?.total ?? 0) > 0 ? 0 : 1, n = 0
    while (days[d]?.total ?? 0) > 0 { n += 1; d += 1 }
    return n
}

// MARK: - Your models

struct Models: View {
    @ObservedObject var store: Store
    static let choices = [("anthropic/claude-fable-5.1", "Fable 5.1"), ("anthropic/claude-opus-5.6", "Opus 5.6"), ("anthropic/claude-opus-4.8", "Opus 4.8"), ("openai/gpt-6.3-astra", "GPT-6.3 Astra"), ("openai/gpt-4o", "GPT-4o")]
    var body: some View {
        Scrolls { VStack(alignment: .leading, spacing: 12) {
            Text("Rename a model, or choose what it is compared with to work out your savings.").font(.system(size: 12)).foregroundStyle(.secondary)
            if store.s.locals.isEmpty { Text("Models appear here once they have been used.").font(.system(size: 13)) }
            ForEach(store.s.locals) { ModelRow(store: store, m: $0).id($0.id + $0.name) }
        }.padding(20) }.frame(width: 520).frame(minHeight: 200)
    }
}

final class Draft: ObservableObject { @Published var name: String; init(_ n: String) { name = n } }

struct ModelRow: View {
    let store: Store, m: LocalModel
    @StateObject private var draft: Draft
    init(store: Store, m: LocalModel) { self.store = store; self.m = m; _draft = StateObject(wrappedValue: Draft(m.name)) }
    private var own: ModelRule? { rule(m.id, rules) }
    private func save(name: String? = nil, equivalent: String? = nil, uncensored: Bool? = nil) {
        let typed = (name ?? draft.name).trimmingCharacters(in: .whitespaces), auto = modelName(m.id, [])
        // Only what differs from automatic is written down
        store.edit(m.id, name: typed.isEmpty || typed == auto ? nil : typed, equivalent: equivalent.map { $0.isEmpty ? nil : $0 } ?? own?.equivalent, uncensored: uncensored ?? own?.uncensored)
    }
    var body: some View {
        let chosen = own?.equivalent ?? ""
        VStack(alignment: .leading, spacing: 8) {
            Text(m.id.split(separator: "/").last.map(String.init) ?? m.id).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(m.id)
            HStack {
                TextField("Name", text: $draft.name).textFieldStyle(.roundedBorder).frame(width: 150).onSubmit { save() }
                if draft.name != m.name { Button("Save") { save() } }
                Spacer()
                Picker("Compared with", selection: Binding(get: { chosen }, set: { save(equivalent: $0) })) {
                    Text(chosen.isEmpty && !m.match.isEmpty ? "Automatic (\(m.match))" : "Automatic").tag("")
                    ForEach(Models.choices, id: \.0) { Text($0.1).tag($0.0) }
                    if !chosen.isEmpty, !Models.choices.contains(where: { $0.0 == chosen }) { Text(m.match).tag(chosen) }
                }.fixedSize()
            }
            Toggle("Uncensored badge", isOn: Binding(get: { m.uncensored }, set: { save(uncensored: $0) })).font(.system(size: 12))
        }.padding(14).background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
    }
}

// MARK: - Share

struct ShareCard: View {
    let s: Snap, all: Bool
    var body: some View {
        let sides = [s.totals] + [s.cloud].compactMap { $0 }
        let local = all ? s.totals.usage[2] : s.totals.month, online = s.cloud.map { all ? $0.usage[2] : $0.month } ?? Usage()
        let days = sides.reduce(into: [Int: Usage]()) { $0.merge($1.days, uniquingKeysWith: plus) }
        let tokens = sides.reduce(into: [String: Double]()) { t, x in t.merge(all ? x.models[2].mapValues(\.total) : x.monthModels, uniquingKeysWith: +) }
        let whole = max(1, local.total + online.total)
        let top = tokens.sorted { ($0.value, $1.key) > ($1.value, $0.key) }.prefix(3).filter { $0.value >= whole * 0.01 }, saver = local.cost > 0
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                Image(systemName: "waveform").font(.system(size: 15, weight: .semibold)).frame(width: 30, height: 30).background(.white.opacity(0.2), in: RoundedRectangle(cornerRadius: 8, style: .continuous))
                Text("My AI, " + (all ? "all time" : "last 30 days")).font(.system(size: 15, weight: .semibold))
            }
            Spacer()
            Text(saver ? "Saved by running AI on my Mac" : "My AI use at API prices").font(.system(size: 14, weight: .medium)).opacity(0.85)
            Text(money(saver ? local.cost : online.cost, s.money)).font(.system(size: 64, weight: .bold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.5)
            Spacer()
            HStack(alignment: .top) {
                fact("Tokens", short(local.total + online.total)); Spacer()
                fact("On my Mac", "\(Int((local.total / whole * 100).rounded()))%"); Spacer()
                fact("Days in a row", "\(streak(days))")
            }
            Spacer()
            VStack(alignment: .leading, spacing: 6) {
                ForEach(Array(top.enumerated()), id: \.offset) { i, m in
                    HStack { Text("\(i + 1)").opacity(0.6); Text(m.key).fontWeight(.semibold); Spacer(); Text("\(Int((m.value / whole * 100).rounded()))%") }.font(.system(size: 14)).monospacedDigit()
                }
            }
            Spacer()
            YearMap(days: days, weeks: 21, color: .white, size: 11.5, gap: 3, tips: false).environment(\.colorScheme, .dark)
            Spacer()
            Text("Localume" + (repository.isEmpty ? "" : " · github.com/" + repository)).font(.system(size: 11, weight: .medium)).opacity(0.75)
        }.padding(28).frame(width: 360, height: 450).foregroundStyle(.white)
            .background(LinearGradient(colors: [Color(red: 0.05, green: 0.52, blue: 0.42), Color(red: 0.06, green: 0.22, blue: 0.48)], startPoint: .topLeading, endPoint: .bottomTrailing))
    }
    func fact(_ n: String, _ v: String) -> some View { VStack(alignment: .leading, spacing: 1) { Text(v).font(.system(size: 22, weight: .bold, design: .rounded)); Text(n).font(.system(size: 11)).opacity(0.75) } }
}

struct Share: View {
    @ObservedObject var store: Store
    @AppStorage("shareAll") var all = false
    @MainActor var image: NSImage? { let r = ImageRenderer(content: ShareCard(s: store.s, all: all)); r.scale = 3; return r.nsImage }
    private var png: Data? { image?.tiffRepresentation.flatMap { NSBitmapImageRep(data: $0)?.representation(using: .png, properties: [:]) } }
    var body: some View {
        VStack(spacing: 14) {
            Segments(names: ["Last 30 days", "All time"], on: Binding(get: { all ? 1 : 0 }, set: { all = $0 == 1 })).frame(width: 240)
            ShareCard(s: store.s, all: all).clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous)).shadow(color: .black.opacity(0.25), radius: 14, y: 6)
            Text("The picture has no project names. Nothing is sent until you share it.").font(.system(size: 11)).foregroundStyle(.secondary)
            HStack {
                Button("Copy") { if let png { NSPasteboard.general.clearContents(); NSPasteboard.general.setData(png, forType: .png) } }
                Button("Save…") {
                    guard let png else { return }
                    let p = NSSavePanel(); p.nameFieldStringValue = "My AI.png"; p.allowedContentTypes = [.png]
                    guard p.runModal() == .OK, let url = p.url else { return }
                    do { try png.write(to: url, options: .atomic) } catch { say("The picture couldn't be saved", error.localizedDescription) }
                }
                Button("Share…") {
                    guard let image, let v = NSApp.keyWindow?.contentView else { return }
                    NSSharingServicePicker(items: [image]).show(relativeTo: NSRect(x: v.bounds.midX, y: v.isFlipped ? v.bounds.maxY - 30 : 30, width: 1, height: 1), of: v, preferredEdge: .minY)
                }.buttonStyle(.borderedProminent)
            }
        }.padding(20).frame(width: 400)
    }
}

// MARK: - Welcome

struct Welcome: View {
    @ObservedObject var store: Store
    @StateObject var login = Login()
    @AppStorage("notifyLimits") var notifyLimits = false
    @AppStorage("notifyDone") var notifyDone = false
    var body: some View {
        let s = store.s
        VStack(spacing: 18) {
            Image(systemName: "waveform").font(.system(size: 32, weight: .semibold)).foregroundStyle(.white).frame(width: 68, height: 68)
                .background(LinearGradient(colors: [Color(red: 0.35, green: 0.72, blue: 1), Color(red: 0.25, green: 0.3, blue: 0.95)], startPoint: .top, endPoint: .bottom), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            VStack(spacing: 4) {
                Text("Localume is in your menu bar").font(.system(size: 20, weight: .bold))
                Text("Click it at the top of your screen to see what your AI is doing.").font(.system(size: 13)).foregroundStyle(.secondary).multilineTextAlignment(.center).fixedSize(horizontal: false, vertical: true)
            }
            VStack(alignment: .leading, spacing: 10) {
                found("Models on this Mac", s.engine.isEmpty ? (s.locals.isEmpty ? "Start Ollama, LM Studio, llama.cpp or oMLX and it appears" : "\(s.locals.count) used so far") : s.model.isEmpty ? s.engine + " is running" : s.model + " on " + s.engine, !s.engine.isEmpty || !s.locals.isEmpty)
                found("Codex", s.tools.contains("Codex") ? "Found, usage is being counted" : "Not used on this Mac", s.tools.contains("Codex"))
                found("Claude Code", s.tools.contains("Claude Code") ? "Found, usage is being counted" : "Not used on this Mac", s.tools.contains("Claude Code"))
            }.padding(16).frame(maxWidth: .infinity, alignment: .leading).background(.primary.opacity(0.05), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
            VStack(spacing: 10) {
                row("Open at login", Binding(get: { login.on }, set: { login.set($0) }))
                row("Notify me about limits and finished work", Binding(get: { notifyLimits && notifyDone }, set: { on in
                    notifyLimits = on; notifyDone = on
                    if on { Notifier.allow { if !$0 { notifyLimits = false; notifyDone = false } } }
                }))
            }.font(.system(size: 13)).padding(.horizontal, 4)
            Text("Everything is counted on your Mac. Localume never sends your usage or conversations anywhere.").font(.system(size: 11)).foregroundStyle(.secondary).multilineTextAlignment(.center)
            Button { Windows.close(.welcome) } label: { Text("Get Started").frame(maxWidth: .infinity) }
                .buttonStyle(.borderedProminent).controlSize(.large).keyboardShortcut(.defaultAction)
        }.padding(28).frame(width: 400)
    }
    func row(_ label: String, _ on: Binding<Bool>) -> some View {
        HStack { Text(label); Spacer(); BlobSwitch(isOn: on) }.accessibilityRepresentation { Toggle(label, isOn: on) }
    }
    func found(_ name: String, _ note: String, _ yes: Bool) -> some View {
        HStack(spacing: 10) {
            Image(systemName: yes ? "checkmark.circle.fill" : "circle.dashed").font(.system(size: 16)).foregroundStyle(yes ? Color.green : .secondary)
            VStack(alignment: .leading, spacing: 1) { Text(name).font(.system(size: 13, weight: .semibold)); Text(note).font(.system(size: 11)).foregroundStyle(.secondary) }
        }.accessibilityElement(children: .combine)
    }
}
