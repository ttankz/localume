// The panel, its chart and the settings in it.
import SwiftUI
import AppKit
import ServiceManagement

// MARK: - Views

func short(_ n: Double) -> String {
    n >= 999_950_000 ? String(format: "%.2fB", n / 1e9) : n >= 999_950 ? String(format: "%.1fM", n / 1e6) : n >= 1e3 ? String(format: "%.1fK", n / 1e3) : String(Int(n))
}
func money(_ v: Double, _ code: String) -> String {
    let style = FloatingPointFormatStyle<Double>.Currency(code: code).presentation(.narrow)
    if v > 0 && v < 0.01 { return "<" + 0.01.formatted(style) }
    return v >= 1000 ? v.formatted(style.precision(.fractionLength(0))) : v.formatted(style)
}
/// With the pennies, so it can be seen counting up.
func exact(_ v: Double, _ code: String) -> String { v.formatted(FloatingPointFormatStyle<Double>.Currency(code: code).presentation(.narrow)) }
func axis(_ n: Double) -> String { n >= 1e9 ? String(format: "%gB", n / 1e9) : n >= 1e6 ? String(format: "%gM", n / 1e6) : n >= 1e3 ? String(format: "%gK", n / 1e3) : n >= 1 ? String(Int(n)) : "0" }

final class Hover: ObservableObject {
    @Published var at: Int?
    private var wait: DispatchWorkItem?
    init(_ h: Int? = nil) { at = h }
    /// Only once the pointer rests there, so passing over on the way to a button opens nothing.
    func rest(_ inside: Bool) {
        wait?.cancel(); wait = nil
        guard inside else { if at != nil { at = nil }; return }
        let w = DispatchWorkItem { [weak self] in self?.at = 0 }
        wait = w; DispatchQueue.main.asyncAfter(deadline: .now() + 0.25, execute: w)
    }
}

final class Login: ObservableObject {
    @Published var on = SMAppService.mainApp.status == .enabled
    func set(_ wanted: Bool) {
        try? wanted ? SMAppService.mainApp.register() : SMAppService.mainApp.unregister()
        on = SMAppService.mainApp.status == .enabled
    }
}

/// The five busiest models get their own colour; the rest are added together as "Other".
struct Palette {
    let names: [String]
    init(_ order: [String]) { names = Array(order.prefix(5)) }
    static let colors: [Color] = [.blue, .purple, .orange, .pink, .teal]
    func slices(_ models: [String: Double]) -> [(name: String, value: Double, color: Color)] {
        let other = models.filter { !names.contains($0.key) }.values.reduce(0, +)
        return names.enumerated().map { ($0.element, models[$0.element] ?? 0, Self.colors[$0.offset]) } + [("Other", other, .gray)]
    }
}

// MARK: - Motion

let liquid = Animation.spring(response: 0.45, dampingFraction: 0.72)
final class From: ObservableObject { var value = 0.0 }   // where the current move started

let rendering = CommandLine.arguments.contains("--render")   // screenshots can't draw glass

extension View {
    /// Apple's Liquid Glass where the Mac has it; unchanged everywhere else.
    @ViewBuilder func liquidGlass<S: Shape>(in shape: S, tint: Color? = nil) -> some View {
        #if compiler(>=6.2)
        if #available(macOS 26, *), !rendering { glassEffect(.regular.tint(tint), in: shape) } else { self }
        #else
        self
        #endif
    }
}

/// A slow pulse. The animator only exists while it is wanted: left idle, it spins the CPU.
struct Breathing: ViewModifier {
    let on: Bool
    func body(content: Content) -> some View {
        if on { content.phaseAnimator([1.0, 1.07]) { icon, size in icon.scaleEffect(size) } animation: { _ in .easeInOut(duration: 1.1) } }
        else { content }
    }
}

/// A number whose digits roll to their new value. Apple's own version of this never gives its memory back.
struct Rolling: View {
    let text: String, size: Double
    @Environment(\.accessibilityReduceMotion) var still
    var body: some View {
        let all = Array(text), high = (size * 1.2).rounded(), font = Font.system(size: size, weight: .semibold, design: .rounded).monospacedDigit()
        HStack(spacing: 0) {
            // Counted from the right, so the pennies stay the pennies when the number gets longer
            ForEach(Array(all.enumerated()).map { (id: all.count - $0.offset, c: $0.element) }, id: \.id) { x in
                if let d = x.c.wholeNumberValue {
                    Text("0").hidden().frame(height: high).overlay(alignment: .top) {
                        VStack(spacing: 0) { ForEach(0..<10, id: \.self) { Text(verbatim: "\($0)").frame(height: high) } }
                            .fixedSize().offset(y: -Double(d) * high)
                            .animation(still || rendering ? nil : .spring(response: 0.45, dampingFraction: 0.86), value: d)
                    }.clipped()
                } else { Text(String(x.c)).frame(height: high) }
            }
        }.font(font).fixedSize().accessibilityElement(children: .ignore).accessibilityLabel(text)
    }
}

/// Drives the bars rising from the baseline.
final class Grow: ObservableObject {
    @Published var up: Bool
    init(_ up: Bool) { self.up = up }
    func replay() { guard !rendering else { return }; up = false; DispatchQueue.main.asyncAfter(deadline: .now() + 0.03) { self.up = true } }
}

/// A pill that stretches like a drop of liquid as it moves between slots.
struct Blob: Shape {
    var position: Double, from: Double, to: Double
    var animatableData: Double { get { position } set { position = newValue } }
    func path(in r: CGRect) -> Path {
        let e = blobEdges(position, from: from, to: to), squash = min(r.height * 0.12, (e.hi - e.lo - 1) * r.height * 0.16)
        let slot = r.width + 4   // the pill is a little narrower than its slot
        let box = CGRect(x: r.minX + e.lo * slot, y: r.minY, width: (e.hi - e.lo) * slot - 4, height: r.height).insetBy(dx: 0, dy: max(0, squash))
        return Capsule().path(in: box)
    }
}

struct Segments: View {
    let names: [String]; @Binding var on: Int
    var height = 26.0, font = 12.0
    @StateObject var start = From()
    @Environment(\.accessibilityReduceMotion) var still
    var body: some View {
        GeometryReader { g in
            let w = g.size.width / Double(names.count)
            ZStack(alignment: .leading) {
                Capsule().fill(.primary.opacity(0.07))
                let pill = Blob(position: Double(on), from: start.value, to: Double(on))
                pill.fill(.primary.opacity(0.14)).liquidGlass(in: pill)
                    .frame(width: w - 4, height: g.size.height - 4)
                    .offset(x: 2)
                    .animation(still ? nil : liquid, value: on)
                HStack(spacing: 0) { ForEach(names.indices, id: \.self) { i in
                    Button {
                        guard i != on else { return }
                        start.value = Double(on); on = i
                    } label: {
                        Text(names[i]).font(.system(size: font, weight: on == i ? .semibold : .regular)).frame(maxWidth: .infinity, maxHeight: .infinity).contentShape(Rectangle())
                    }.buttonStyle(.plain).accessibilityAddTraits(on == i ? .isSelected : [])
                } }
            }
        }.frame(height: height)
    }
}

struct BlobSwitch: View {
    @Binding var isOn: Bool
    @StateObject var start = From()
    @Environment(\.accessibilityReduceMotion) var still
    var body: some View {
        let position = isOn ? 1.0 : 0.0
        ZStack(alignment: .leading) {
            Capsule().fill(.primary.opacity(0.16))
            Capsule().fill(Color.green).opacity(position)
            let knob = Knob(position: position, from: start.value, to: position)
            knob.fill(.white).liquidGlass(in: knob, tint: .white).shadow(color: .black.opacity(0.3), radius: 1.5, y: 1)
        }
        .animation(still ? nil : liquid, value: isOn)
        .frame(width: 34, height: 20).contentShape(Capsule())
        .onTapGesture { start.value = position; isOn.toggle() }
    }
    struct Knob: Shape {
        var position: Double, from: Double, to: Double
        var animatableData: Double { get { position } set { position = newValue } }
        func path(in r: CGRect) -> Path {
            let e = blobEdges(position, from: from, to: to), d = r.height - 4, travel = r.width - r.height
            return Capsule().path(in: CGRect(x: r.minX + 2 + e.lo * travel, y: r.minY + 2, width: d + (e.hi - e.lo - 1) * travel, height: d))
        }
    }
}

/// Settings pour out of the gear: a drop that grows from the top right corner, width first, then height.
struct Pour: Shape {
    var progress: Double, from: Double, to: Double
    var animatableData: Double { get { progress } set { progress = newValue } }
    func path(in r: CGRect) -> Path {
        let e = blobEdges(progress, from: from, to: to)
        let wide = max(0, min(1, e.hi - 1)), tall = max(0, min(1, e.lo))   // one edge leads, the other follows
        let w = (r.width + 40) * (to > from ? wide : tall), h = (r.height + 40) * (to > from ? tall : wide)
        guard w > 0.5, h > 0.5 else { return Path() }
        let round = max(16, min(w, h) / 2 * (1 - max(0, min(1, progress))))
        return RoundedRectangle(cornerRadius: min(round, min(w, h) / 2), style: .continuous).path(in: CGRect(x: r.maxX + 20 - w, y: r.minY - 20, width: w, height: h))
    }
}

/// What a token total is made of. The three add up to it.
func breakdown(_ u: Usage) -> [(String, Double)] {
    [("Written", u.output), ("Read, new", u.input - u.cached), ("Read from cache", u.cached)]
}

struct UsageChart: View {
    let bars: [Bucket], period: Int, palette: Palette, cloud: Bool, money: (Double) -> String
    @ObservedObject var hov: Hover
    @ObservedObject var grow: Grow
    @Environment(\.accessibilityReduceMotion) var still
    let high = 78.0, gutter = 34.0
    func date(_ d: Date, _ format: String) -> String { let f = DateFormatter(); f.setLocalizedDateFormatFromTemplate(format); return f.string(from: d) }
    func name(_ i: Int) -> String {
        let d = bars[i].start
        if period == 0 { return String(format: "%02d:00 – %02d:00", i, (i + 1) % 24) }
        if bars[i].days == 7 { return "Week of " + date(d, "d MMM") }
        if bars[i].days > 1 { return "\(bars[i].days) days from " + date(d, "d MMM yyyy") }
        if Calendar.current.isDateInToday(d) { return "Today" }
        return date(d, "EEEE d MMM")
    }
    func tick(_ i: Int) -> String {
        switch period {
        case 0: return i % 6 == 0 ? String(format: "%02d", i) : ""
        case 1: return date(bars[i].start, "EEE")
        default: return i % max(1, Int(ceil(Double(bars.count) / 4))) == 0 ? date(bars[i].start, "d MMM") : ""
        }
    }
    var body: some View {
        let top = roundTop(bars.map(\.u.total).max() ?? 0), gap = period == 1 ? 10.0 : bars.count > 20 ? 3.0 : 5.0
        VStack(spacing: 4) {
            ZStack(alignment: .topLeading) {
                VStack(spacing: 0) { ForEach(0..<3, id: \.self) { k in
                    HStack(spacing: 6) {
                        Rectangle().fill(.primary.opacity(k == 2 ? 0.18 : 0.08)).frame(height: 0.5)
                        Text(axis(top * Double(2 - k) / 2)).font(.system(size: 9)).foregroundStyle(.secondary).monospacedDigit().frame(width: gutter - 6, alignment: .leading)
                    }.frame(height: 0)
                    if k < 2 { Spacer(minLength: 0) }
                } }.frame(height: high)
                GeometryReader { g in
                    HStack(alignment: .bottom, spacing: gap) { ForEach(bars.indices, id: \.self) { i in
                        let slices = palette.slices(bars[i].models), heights = barHeights(slices.map(\.value), top: top, high: high)
                        // One flat colour per model, with a hairline between them so the stack reads clearly
                        VStack(spacing: 0) { ForEach(Array(slices.indices.reversed()), id: \.self) { k in
                            if heights[k] > 0 { Rectangle().fill(slices[k].color).frame(height: heights[k])
                                .overlay(alignment: .top) { Rectangle().fill(Color(nsColor: .windowBackgroundColor).opacity(0.5)).frame(height: 0.5) } }
                        } }
                        .frame(maxWidth: .infinity).clipShape(UnevenRoundedRectangle(topLeadingRadius: 2.5, topTrailingRadius: 2.5, style: .continuous))
                        .scaleEffect(y: grow.up || still ? 1 : 0.001, anchor: .bottom)
                        .animation(grow.up ? .spring(response: 0.5, dampingFraction: 0.68).delay(0.35 * Double(i) / Double(bars.count)) : nil, value: grow.up)
                        .opacity(hov.at == nil || hov.at == i ? 1 : 0.35)
                        .animation(.easeOut(duration: 0.15), value: hov.at)
                    } }
                    .frame(width: g.size.width, height: high, alignment: .bottom).contentShape(Rectangle())
                    .onContinuousHover { p in
                        var n: Int? = nil
                        if case .active(let at) = p, !bars.isEmpty { n = min(bars.count - 1, max(0, Int(at.x / g.size.width * Double(bars.count)))) }
                        if n != hov.at { hov.at = n }
                    }
                    .overlay(alignment: .bottomLeading) {
                        ZStack(alignment: .bottomLeading) {
                            if let i = hov.at, i < bars.count {
                                let x = (Double(i) + 0.5) / Double(bars.count) * g.size.width
                                ZStack(alignment: .bottomLeading) {
                                    Rectangle().fill(.secondary.opacity(0.6)).frame(width: 1, height: high + 6).offset(x: x - 0.5)
                                    card(i).offset(x: min(max(-4, x - 95), g.size.width + gutter - 186), y: -(high + 6))
                                }.transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .bottom)))
                            }
                        }
                        .animation(still ? nil : .spring(response: 0.28, dampingFraction: 0.85), value: hov.at)
                        .allowsHitTesting(false)
                    }
                }.frame(height: high).padding(.trailing, gutter)
            }
            HStack(spacing: gap) { ForEach(bars.indices, id: \.self) { i in
                Color.clear.frame(maxWidth: .infinity).frame(height: 11).overlay(alignment: period == 1 ? .center : .leading) { Text(tick(i)).font(.system(size: 9)).foregroundStyle(hov.at == i ? .primary : .secondary).fixedSize() }
            } }.padding(.trailing, gutter)
        }
    }
    func card(_ i: Int) -> some View {
        let x = bars[i]
        func line(_ l: String, _ v: String, _ c: Color? = nil) -> some View {
            HStack(spacing: 5) { if let c { Circle().fill(c).frame(width: 6, height: 6) }; Text(l).foregroundStyle(.secondary).lineLimit(1); Spacer(); Text(v).fontWeight(.medium).monospacedDigit() }
        }
        return VStack(alignment: .leading, spacing: 4) {
            Text(name(i)).font(.system(size: 11, weight: .semibold))
            if x.answers == 0 { Text("Nothing ran").foregroundStyle(.secondary) } else {
                ForEach(palette.slices(x.models).filter { $0.value > 0 }, id: \.name) { m in line(m.name, short(m.value), m.color) }
                Divider()
                ForEach(breakdown(x.u), id: \.0) { line($0.0, short($0.1)) }
                Divider()
                line(cloud ? "Requests" : "Answers", short(x.answers))
                if x.seconds > 0 { line("Average speed", String(format: "%.0f t/s", x.u.output / x.seconds)) }
                if x.u.cost > 0 { line("API equivalent", money(x.u.cost)) }
            }
        }.font(.system(size: 10)).padding(10).frame(width: 190, alignment: .leading)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
    }
}

/// The window this is in, and whether it is on screen.
final class Place: ObservableObject {
    @Published var open = false
    weak var window: NSWindow?
}
struct FindWindow: NSViewRepresentable {
    let found: (NSWindow?) -> Void
    final class Probe: NSView {
        var found: ((NSWindow?) -> Void)?
        override func viewDidMoveToWindow() { found?(window) }
    }
    func makeNSView(context: Context) -> Probe { let v = Probe(); v.found = found; return v }
    func updateNSView(_ v: Probe, context: Context) {}
}

/// Sinks a little while pressed.
struct Press: ButtonStyle {
    func makeBody(configuration c: Configuration) -> some View { c.label.scaleEffect(c.isPressed ? 0.98 : 1).animation(.spring(response: 0.25, dampingFraction: 0.7), value: c.isPressed) }
}

/// What the menu bar shows. Before there was a choice, there was a switch for the text.
func barChoice(_ chosen: String) -> String {
    chosen.isEmpty ? (UserDefaults.standard.object(forKey: "showBarText") as? Bool == false ? "icon" : "model") : chosen
}

struct Panel: View {
    let s: Snap
    var store: Store? = nil, live = true
    var takeover = Store.Takeover()
    var pourAt: Double? = nil   // for screenshots of the transition
    @AppStorage("period") var saved = 0
    @AppStorage("source") var source = ""   // "local" or "cloud"; empty until you choose
    @AppStorage("readCloud") var readCloud = true
    @StateObject var hov = Hover()
    @StateObject var overTotal = Hover(CommandLine.arguments.contains("--breakdown") ? 0 : nil)   // is the pointer on the total?
    @AppStorage("barShows") var barShows = ""
    @AppStorage("notifyLimits") var notifyLimits = false
    @AppStorage("notifyDone") var notifyDone = false
    @StateObject var login = Login()
    @AppStorage("settingsOpen") var settingsOpen = false
    @AppStorage("showTasks") var showTasks = true
    @AppStorage("hidLow") var hidLow = 0.0   // when the limit you closed the warning of resets
    @AppStorage("showCost") var showCost = true
    @AppStorage("showBadge") var showBadge = true
    @AppStorage("currency") var chosenCurrency = ""
    @StateObject var pourStart = From()
    @Environment(\.accessibilityReduceMotion) var still
    @StateObject var grow = Grow(rendering)
    @ObservedObject var updater = Updater.shared
    @AppStorage("autoCheck") var autoCheck = true
    @StateObject var me = Place()
    @Environment(\.dismiss) var dismiss
    var shown: Bool { me.open }
    var period: Int { min(2, max(0, saved)) }
    /// Until you choose, start on whichever side has something to show.
    var onCloud: Bool {
        guard readCloud, let c = s.cloud else { return false }
        return source.isEmpty ? s.totals.usage[2].total == 0 && c.usage[2].total > 0 : source == "cloud"
    }
    var totals: Totals { onCloud ? s.cloud ?? s.totals : s.totals }
    var tint: Color { switch s.phase { case .writing, .working: .green; case .reading: .cyan; case .loading: .orange; case .idle: .blue; default: .gray } }

    /// Closes the panel as a click elsewhere does, then goes on. Closing its window directly, or opening another in the same moment,
    /// leaves macOS thinking it is still open, and the next click on the icon does nothing.
    func leave(_ then: @escaping () -> Void) {
        let w = me.window
        dismiss()
        DispatchQueue.main.async {
            if #unavailable(macOS 26) { w?.close() }   // there it doesn't always listen to dismiss
            then()
        }
    }
    func show(_ kind: Kind) { leave { Windows.show(kind, store) } }

    func module<V: View>(fill: Bool = false, @ViewBuilder _ v: () -> V) -> some View {
        v().padding(12).frame(maxWidth: .infinity, maxHeight: fill ? .infinity : nil, alignment: .leading).background(.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
    }
    func title(_ t: String, _ icon: String, _ c: Color) -> some View {
        HStack(spacing: 4) { Image(systemName: icon).font(.system(size: 10, weight: .semibold)); Text(t).font(.system(size: 11, weight: .semibold)) }.foregroundStyle(c)
    }
    func big(_ v: String, _ unit: String = "", _ size: Double = 24) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Rolling(text: v, size: size)
            if !unit.isEmpty { Text(unit).font(.system(size: 11, weight: .medium)).foregroundStyle(.secondary) }
        }.lineLimit(1)
    }

    var updateDot: Bool { updater.available != nil && !settingsOpen }
    var gearLabel: String { settingsOpen ? "Close settings" : updateDot ? "Settings, update available" : "Settings" }

    var header: some View {
        HStack(spacing: 10) {
            Image(systemName: s.busy ? "waveform" : "cpu").font(.system(size: 17, weight: .medium)).foregroundStyle(.white)
                .symbolEffect(.variableColor.iterative, isActive: s.busy && live && shown && !still)
                .frame(width: 36, height: 36).background(tint.gradient, in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                .animation(.easeInOut(duration: 0.6), value: s.phase)
                .modifier(Breathing(on: s.busy && live && shown && !still))
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(s.model.isEmpty ? (onCloud && vacant && !s.tools.isEmpty ? s.tools.sorted(by: >).joined(separator: " & ") : "Local AI") : s.model).font(.system(size: 15, weight: .semibold)).lineLimit(1)
                    if showBadge && s.uncensored && !s.model.isEmpty {
                        Text("UNCENSORED").font(.system(size: 7.5, weight: .bold)).kerning(0.3).foregroundStyle(.white).fixedSize()
                            .padding(.horizontal, 5).padding(.vertical, 2).background(.red, in: Capsule())
                    }
                }
                HStack(spacing: 4) {
                    Text(onCloud && vacant ? "No model on this Mac" : s.phase.rawValue)
                    if s.busy, let b = s.since { if live { Text(b, style: .timer).monospacedDigit() } else { Text("0:12") } }
                    if s.waiting > 0 { Text("· \(s.waiting) waiting") }
                    if !s.engine.isEmpty && !(onCloud && vacant) { Text("· \(s.engine)") }
                }.font(.system(size: 12)).foregroundStyle(.secondary).lineLimit(1)
            }
            Spacer(minLength: 0)
            Button {
                hov.at = nil; pourStart.value = settingsOpen ? 1 : 0
                withAnimation(still ? nil : .spring(response: 0.55, dampingFraction: 0.82)) { settingsOpen.toggle() }
            } label: {
                Image(systemName: settingsOpen ? "xmark" : "gearshape").contentTransition(.symbolEffect(.replace)).font(.system(size: 14)).frame(width: 26, height: 26).contentShape(Rectangle())
                    .overlay(alignment: .topTrailing) { if updateDot { Circle().fill(.blue).frame(width: 7, height: 7).offset(x: -2, y: 2).transition(.scale) } }
                    .animation(still ? nil : .spring(response: 0.35, dampingFraction: 0.6), value: updateDot)
            }.buttonStyle(.plain).foregroundStyle(.secondary).keyboardShortcut(",").accessibilityLabel(gearLabel).help(gearLabel)
        }.padding(.horizontal, 4)
    }

    var vacant: Bool { s.phase == .off || s.phase == .empty }

    /// What to say under the big number.
    var costNote: String {
        let u = totals.usage[period], missing = u.total > 0 ? totals.unpriced[period] / u.total : 0
        if u.total == 0 { return onCloud ? "No Codex or Claude Code use yet" : "Counts up as your own models work" }
        if missing >= 0.999 { return onCloud || !s.pricedAs.isEmpty ? "Getting prices…" : "No price match for your models yet" }
        let rest = missing >= 0.005 ? " · \(max(1, Int((missing * 100).rounded())))% unpriced" : ""
        if onCloud {
            if period == 0, let later = totals.later, later.cost > u.cost * 0.02 { return "Heading for \(money(u.cost + later.cost, s.money)) today" + rest }
            return "At API prices, not your subscription bill" + rest
        }
        let top = totals.costs[period].max { $0.value < $1.value }.flatMap { s.pricedAs[$0.key] }
        return (top.map { "Compared with paying for \($0)" } ?? "Compared with paying online") + rest
    }

    var hero: some View {
        let u = totals.usage[period], missing = u.total > 0 ? totals.unpriced[period] / u.total : 0
        return Button { show(.details) } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack {
                    title(onCloud ? "API Equivalent" : "Saved by Running Locally", onCloud ? "banknote.fill" : "leaf.fill", .green)
                    Spacer()
                    Image(systemName: "chevron.right").font(.system(size: 10, weight: .semibold)).foregroundStyle(.tertiary)
                }
                big(missing >= 0.999 ? "–" : exact(u.cost + (onCloud ? 0 : s.extra), s.money), "", 34).id("\(onCloud) \(period)")
                Text(costNote).font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1).minimumScaleFactor(0.8)
            }.padding(14).frame(maxWidth: .infinity, alignment: .leading)
                .background(LinearGradient(colors: [.green.opacity(0.20), .green.opacity(0.07)], startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
                .contentShape(Rectangle())
        }.buttonStyle(Press()).help("See every model, project and day").accessibilityHint("Opens the details")
    }

    /// "at 16:40", or "on Tuesday" if that is another day.
    func moment(_ t: Double) -> String {
        let d = Date(timeIntervalSince1970: t)
        if t - Date().timeIntervalSince1970 < 120 { return "any minute" }
        return Calendar.current.isDateInToday(d) || t - Date().timeIntervalSince1970 < 6 * 3600 ? "at " + d.formatted(date: .omitted, time: .shortened) : "on " + d.formatted(.dateTime.weekday(.wide))
    }

    /// The plan that is about to run out, unless you closed the warning. Worth showing whichever side you are on.
    var low: Limit? {
        guard readCloud, let l = runningLow(s.limits, ends: s.ends, at: Date().timeIntervalSince1970), abs((l.resets ?? 0) - hidLow) > 900 else { return nil }
        return l
    }
    func carryOn(_ w: Work) {
        let wait = s.limits.filter { $0.tool == w.tool && $0.model.isEmpty && $0.used >= 80 }.max { $0.used < $1.used }
        leave { store?.carryOn(w, wait: low ?? wait) }
    }
    func neverStop(_ l: Limit) -> some View {
        let work = takeover.work.filter { $0.tool == l.tool } + takeover.work.filter { $0.tool != l.tool }, ready = takeover.model != nil && !takeover.claude.isEmpty
        return module { VStack(alignment: .leading, spacing: 7) {
            HStack {
                title(l.used >= 100 ? "Limit Reached" : "Running Low", "exclamationmark.triangle.fill", .orange)
                Spacer()
                Button { hidLow = l.resets ?? 0 } label: { Image(systemName: "xmark").font(.system(size: 9, weight: .semibold)).frame(width: 20, height: 14).contentShape(Rectangle()) }
                    .buttonStyle(.plain).foregroundStyle(.tertiary).help("Hide until it resets").accessibilityLabel("Hide this warning")
            }
            Text(l.used >= 100 ? "\(l.tool) is used up. It's back in \(span((l.resets ?? 0) - Date().timeIntervalSince1970))." : s.ends[l.name].map { "\(l.tool) runs out " + moment($0) + "." } ?? "\(l.tool) has \(Int((100 - l.used).rounded()))% left, and resets in \(span((l.resets ?? 0) - Date().timeIntervalSince1970)).")
                .font(.system(size: 13)).fixedSize(horizontal: false, vertical: true)
            if ready && !work.isEmpty || !takeover.looked && !rendering {   // the same size while it is still looking
                let w = work.first, m = takeover.model
                Button { if let w, m != nil { carryOn(w) } } label: { Label("Continue on this Mac", systemImage: "laptopcomputer").font(.system(size: 12, weight: .semibold)).foregroundStyle(.white).frame(maxWidth: .infinity).frame(height: 28).background(.blue, in: RoundedRectangle(cornerRadius: 8, style: .continuous)).contentShape(Rectangle()) }
                    .buttonStyle(Press()).opacity(w == nil ? 0.5 : 1).help("Opens \(w?.project ?? "your project") in Claude Code, using \(m?.name ?? "a local model"). It gets a short summary of where you were.")
                HStack(spacing: 3) {
                    Text(w.flatMap { w in m.map { "\(w.project) with \($0.name)" } } ?? "Looking for a local model…").lineLimit(1).truncationMode(.middle)
                    Spacer(minLength: 4)
                    if work.count > 1 {
                        Menu("Other project") { ForEach(Array(work.dropFirst().enumerated()), id: \.offset) { _, o in Button("\(o.project) (\(o.tool))") { carryOn(o) } } }.menuStyle(.borderlessButton).fixedSize()
                    }
                }.font(.system(size: 10)).foregroundStyle(.secondary)
            } else {
                Text(takeover.claude.isEmpty && takeover.model != nil ? "Install Claude Code to carry on with a model on this Mac." : takeover.model != nil ? "No recent project to carry on with." : "Start a local model and you can carry on here.").font(.system(size: 11)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        } }
    }

    var limits: some View {
        module(fill: true) { VStack(alignment: .leading, spacing: 7) {
            HStack {
                title("Plan Limits", "gauge.with.dots.needle.67percent", .indigo)
                Spacer()
                if low == nil, let m = takeover.model, let w = takeover.work.first, !takeover.claude.isEmpty {
                    Button { carryOn(w) } label: { HStack(spacing: 3) { Image(systemName: "laptopcomputer"); Text("Use my Mac") }.font(.system(size: 10, weight: .medium)).contentShape(Rectangle()) }
                        .buttonStyle(.plain).foregroundStyle(.secondary).help("Carry on with \(w.project) in Claude Code, using \(m.name) on this Mac")
                }
            }
            ForEach(s.limits, id: \.name) { l in
                VStack(spacing: 3) {
                    HStack(spacing: 4) {
                        Text(l.tool).fontWeight(.medium); Text(l.window).foregroundStyle(.secondary)
                        Spacer()
                        if let r = l.resets { Text("resets in " + span(r - Date().timeIntervalSince1970)).foregroundStyle(.secondary) }
                        Text("\(Int(l.used.rounded()))%").fontWeight(.semibold).monospacedDigit()
                    }.font(.system(size: 11)).lineLimit(1)
                    Capsule().fill(.primary.opacity(0.1)).frame(height: 5).overlay(alignment: .leading) {
                        GeometryReader { g in Capsule().fill(l.used >= 95 ? Color.red : l.used >= 80 ? .orange : .indigo).frame(width: max(5, g.size.width * min(1, l.used / 100))) }
                    }
                    if let end = s.ends[l.name] {
                        Text("At this pace, runs out " + moment(end)).font(.system(size: 10)).foregroundStyle(.orange).frame(maxWidth: .infinity, alignment: .leading)
                    }
                }.accessibilityElement(children: .combine)
            }
            if s.limits.isEmpty { Text("No limits reported yet").font(.system(size: 11)).foregroundStyle(.secondary) }
        } }
    }

    var mac: some View {
            HStack(spacing: 10) {
                module(fill: true) { VStack(alignment: .leading, spacing: 3) {
                    title("Speed", "bolt.fill", .green)
                    big(s.lastOut > 0 ? String(format: "%.0f", s.speed) : "–", "tokens/s")
                    Text(s.lastOut > 0 && s.firstToken < 0 ? "Measured while writing" : s.lastOut > 0 ? "First word " + (s.firstToken < 0.1 ? "under 0.1s" : String(format: "%.1fs", s.firstToken)) : "No answers yet").font(.system(size: 10)).foregroundStyle(.secondary)
                } }
                module(fill: true) { HStack(spacing: 0) {
                    VStack(alignment: .leading, spacing: 3) {
                        HStack(spacing: 4) {
                            title("Memory", "memorychip.fill", .indigo)
                            if s.unload != nil && !s.busy {
                                Button { store?.unload() } label: { Image(systemName: "eject.fill").font(.system(size: 9)).frame(width: 18, height: 14).contentShape(Rectangle()) }
                                    .buttonStyle(.plain).foregroundStyle(.secondary).disabled(store?.unloading ?? false).help("Unload \(s.model) to free its memory").accessibilityLabel("Unload model")
                            }
                        }
                        big(s.memory > 0 ? String(format: "%.0f", s.memory) : "–", "GB")
                        Text("\(s.freeRAM)% of Mac free").font(.system(size: 10)).foregroundStyle(.secondary)
                    }
                    Spacer(minLength: 4)
                    ZStack {
                        Circle().stroke(.primary.opacity(0.1), lineWidth: 5)
                        Circle().trim(from: 0, to: Double(100 - s.freeRAM) / 100).stroke(s.freeRAM < 10 ? Color.red : .indigo, style: StrokeStyle(lineWidth: 5, lineCap: .round)).rotationEffect(.degrees(-90))
                    }.frame(width: 32, height: 32).accessibilityHidden(true)
                } }
            }
    }

    func toggle(_ label: String, _ on: Binding<Bool>) -> some View {
        HStack { Text(label); Spacer(); BlobSwitch(isOn: on) }
            .accessibilityRepresentation { Toggle(label, isOn: on) }
    }

    /// A notification switch: macOS has to agree as well.
    func notice(_ on: Binding<Bool>) -> Binding<Bool> {
        Binding(get: { on.wrappedValue }, set: { wanted in
            on.wrappedValue = wanted
            if wanted { Notifier.allow { ok in if !ok { on.wrappedValue = false; say("Notifications are off for Localume", "Turn them on in System Settings, under Notifications, then try again.") } } }
        })
    }

    var settings: some View {
        VStack(alignment: .leading, spacing: 10) {
            module { VStack(alignment: .leading, spacing: 8) {
                title("General", "gearshape.fill", .gray)
                toggle("Open at login", Binding(get: { login.on }, set: { login.set($0) }))
                HStack {
                    Text("Menu bar shows"); Spacer()
                    Picker("Menu bar shows", selection: Binding(get: { barChoice(barShows) }, set: { barShows = $0 })) {
                        Text("Model and speed").tag("model"); Text("Tokens today").tag("tokens"); Text("Money saved").tag("saved"); Text("Limit used").tag("limit"); Text("Icon only").tag("icon")
                    }.labelsHidden().fixedSize()
                }
            } }
            module { VStack(alignment: .leading, spacing: 8) {
                title("Notifications", "bell.fill", .red)
                toggle("Plan limit at 80% and 95%", notice($notifyLimits))
                toggle("Local model finished or waiting", notice($notifyDone))
            } }
            module { VStack(alignment: .leading, spacing: 8) {
                title("Panel", "rectangle.grid.1x2.fill", .blue)
                toggle("Current tasks", $showTasks)
                toggle("Savings and API cost", $showCost)
                toggle("Codex and Claude Code", $readCloud)
                toggle("Uncensored badge", $showBadge)
                HStack {
                    Text("Currency"); Spacer()
                    Picker("Currency", selection: $chosenCurrency) {
                        Text("Automatic (\(automaticCurrency))").tag("")
                        ForEach(["GBP", "USD", "EUR", "CAD", "AUD", "CHF", "JPY", "INR"], id: \.self) { Text($0).tag($0) }
                    }.labelsHidden().fixedSize()
                }
            } }
            module { VStack(alignment: .leading, spacing: 6) {
                title("Updates", "arrow.down.circle.fill", .green)
                HStack {
                    Text("Version \(appVersion)")
                    Spacer()
                    if updater.busy { ProgressView().controlSize(.small) }
                    else if let new = updater.available { Button("Update to \(new.version)") { updater.update() }.buttonStyle(.borderedProminent).controlSize(.small) }
                    else if !repository.isEmpty { Button("Check for Updates") { updater.check() }.controlSize(.small) }
                }
                let note = repository.isEmpty ? "Updates work when Localume is installed from its GitHub page." : updater.status
                if !repository.isEmpty {
                    toggle("Check automatically", Binding(get: { autoCheck }, set: { autoCheck = $0; if $0 { Task { await updater.quietCheck() } } }))
                }
                if !note.isEmpty { Text(note).font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true) }
            } }
            module { VStack(alignment: .leading, spacing: 6) {
                title("Advanced", "doc.text.fill", .indigo)
                Text("Names and price matches are in Your Models. Engine ports are in the settings file.").font(.system(size: 10)).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if Settings.shared.broken {
                    Text("There's a mistake in the file, so it's being ignored. Look for curly quotes or a missing comma.").font(.system(size: 10)).foregroundStyle(.orange).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button("Your Models…") { show(.models) }
                    Button("Open Settings File") { openSettingsFile() }
                }.controlSize(.small)
            } }
        }.font(.system(size: 12))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            // Both screens stay laid out, so the panel never changes size mid-animation
            let progress = pourAt ?? (settingsOpen ? 1 : 0)
            let drop = Pour(progress: progress, from: pourAt == nil ? pourStart.value : 0, to: pourAt == nil ? (settingsOpen ? 1 : 0) : 1)
            ZStack(alignment: .top) {
                VStack(alignment: .leading, spacing: 10) { usage }
                    .mask { Rectangle().padding(-24).overlay { drop.blendMode(.destinationOut) }.compositingGroup() }
                    .allowsHitTesting(!settingsOpen).accessibilityHidden(settingsOpen)
            }
            // As tall as the rest of the panel, and scrolls if that isn't enough
            .overlay(alignment: .top) {
                Group { if rendering { Color.clear.overlay(alignment: .top) { settings }.clipped() } else { ScrollView { settings }.scrollIndicators(.never) } }
                    .mask { drop }.allowsHitTesting(settingsOpen).accessibilityHidden(!settingsOpen)
            }
            .overlay { drop.fill(.primary.opacity(0.1 * max(0, sin(progress * .pi)))).allowsHitTesting(false) }
            .animation(still ? nil : .spring(response: 0.55, dampingFraction: 0.82), value: settingsOpen)
            HStack(spacing: 14) {
                Button("Details") { show(.details) }.buttonStyle(.plain)
                Button("Share") { show(.share) }.buttonStyle(.plain)
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }.buttonStyle(.plain).keyboardShortcut("q")
            }.font(.system(size: 11)).foregroundStyle(.secondary).padding(.horizontal, 6)
        }.padding(14).frame(width: 330)
            .background { if !rendering { FindWindow { w in if let w { me.window = w; seen(w.isKeyWindow) } } } }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didBecomeKeyNotification)) { if $0.object as? NSWindow === me.window { seen(true) } }
            .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { if $0.object as? NSWindow === me.window { seen(me.window?.isVisible ?? false) } }
            .onAppear { seen(true); grow.replay() }
            .onDisappear { seen(false); settingsOpen = false; hov.at = nil; overTotal.rest(false) }
            .onChange(of: saved) { grow.replay() }
            .onChange(of: onCloud) { hov.at = nil; grow.replay() }
    }

    /// The panel came on screen or left it.
    func seen(_ open: Bool) {
        guard !rendering, me.open != open else { return }
        me.open = open; panelOpen = open
        if open { store?.wake(); grow.replay() }
    }

    @ViewBuilder var usage: some View {
        let u = totals.usage[period], bars = totals.series[period], palette = Palette(onCloud ? s.cloudOrder : s.order)
        let shown = palette.slices(bars.reduce(into: [:]) { $0.merge($1.models, uniquingKeysWith: +) }).filter { $0.value > 0 }
            if s.phase == .off && !onCloud && !bars.isEmpty && s.totals.usage[2].total == 0 {
                module { VStack(alignment: .leading, spacing: 5) {
                    title("Getting Started", "sparkles", .blue)
                    Text("Start oMLX, Ollama, llama.cpp, LM Studio or Magnitude. Localume finds it by itself.").font(.system(size: 12)).fixedSize(horizontal: false, vertical: true)
                } }
            }
            HStack(spacing: 8) {
                if readCloud && s.cloud != nil {
                    Segments(names: ["Local", "Cloud"], on: Binding(get: { onCloud ? 1 : 0 }, set: { source = $0 == 1 ? "cloud" : "local" })).frame(width: 118)
                        .help("Local: models on this Mac. Cloud: Codex and Claude Code on this Mac.")
                }
                Segments(names: ["Today", "7 Days", "All"], on: Binding(get: { period }, set: { hov.at = nil; saved = $0 }))
            }
            if showTasks && (s.busy || !s.tasks.isEmpty) {
                module { VStack(alignment: .leading, spacing: 5) {
                    title(s.busy ? "Doing Now" : "Waiting for You", s.busy ? "sparkles" : "hand.raised.fill", s.busy ? tint : .orange)
                    if s.tasks.isEmpty { Text("Answering a request").font(.system(size: 13)) }
                    ForEach(Array(s.tasks.enumerated()), id: \.offset) { _, t in Text(t).font(.system(size: 13)).lineLimit(2).foregroundStyle(t.hasPrefix("Needs") ? .orange : .primary) }
                } }
            }
            if let low { neverStop(low) }
            if showCost { hero }
            if vacant { if onCloud { limits.fixedSize(horizontal: false, vertical: true) } } else if readCloud && s.cloud != nil {
                // As tall as the taller of the two, so the panel keeps its size when you switch
                ZStack { limits; mac }.hidden().accessibilityHidden(true).overlay { if onCloud { limits } else { mac } }.fixedSize(horizontal: false, vertical: true)
            } else { mac.fixedSize(horizontal: false, vertical: true) }
            module { VStack(alignment: .leading, spacing: 10) {
                HStack(alignment: .top, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) { title("Tokens Used", "chart.bar.fill", .blue); big(short(u.total), "", 24).id("\(onCloud) \(period)") }
                    .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    .onHover { overTotal.rest($0) }
                    .overlay(alignment: .topLeading) {
                        ZStack(alignment: .topLeading) {
                            if overTotal.at != nil { totalCard(u).transition(.opacity.combined(with: .scale(scale: 0.96, anchor: .top))) }
                        }
                        .offset(x: -4, y: 56)
                        .animation(still ? nil : .spring(response: 0.28, dampingFraction: 0.85), value: overTotal.at)
                        .allowsHitTesting(false)
                    }
                    .accessibilityElement(children: .ignore)
                    .accessibilityLabel("Tokens used: " + short(u.total) + ". " + (breakdown(u) + bothSides).map { $0.0 + " " + short($0.1) }.joined(separator: ", "))
                    if period == 0, let pace { Text(pace).font(.system(size: 10)).foregroundStyle(.secondary) }
                }.zIndex(overTotal.at == nil ? 0 : 2)   // above the chart only while its card is open
                if bars.isEmpty {
                    Text("Counting…").font(.system(size: 11)).foregroundStyle(.secondary)
                } else if u.total == 0 {   // same height as the chart
                    Text((onCloud ? ["No Codex or Claude Code use today", "No Codex or Claude Code use in the last 7 days", "No Codex or Claude Code use yet"] : ["Nothing used yet today", "Nothing used in the last 7 days", "Nothing used yet"])[period]).font(.system(size: 11)).foregroundStyle(.secondary).frame(maxWidth: .infinity).frame(height: 93)
                } else {
                    UsageChart(bars: bars, period: period, palette: palette, cloud: onCloud, money: { money($0, s.money) }, hov: hov, grow: grow).zIndex(1)
                }
                if !shown.isEmpty {
                    LazyVGrid(columns: Array(repeating: GridItem(.flexible(), alignment: .leading), count: 3), alignment: .leading, spacing: 4) {
                        ForEach(shown, id: \.name) { m in HStack(spacing: 4) { Circle().fill(m.color).frame(width: 6, height: 6); Text(m.name).lineLimit(1) } }
                    }.font(.system(size: 10)).foregroundStyle(.secondary)
                        .frame(minHeight: mostNames > 3 ? 29 : nil, alignment: .top)
                }
            } }.zIndex(1)
    }

    /// The longest list of names under any of the charts. Room is kept for it, so the panel keeps its size when you switch.
    var mostNames: Int {
        [(s.totals, s.order), (readCloud ? s.cloud ?? s.totals : s.totals, readCloud && s.cloud != nil ? s.cloudOrder : s.order)].flatMap { t, order in
            t.series.map { bars in Palette(order).slices(bars.reduce(into: [:]) { $0.merge($1.models, uniquingKeysWith: +) }).filter { $0.value > 0 }.count }
        }.max() ?? 0
    }

    /// Today against the same time on an average day.
    var pace: String? {
        guard let usual = totals.byNow?.total, let rest = totals.later?.total, usual > 0.05 * (usual + rest), totals.usage[0].total > 0 else { return nil }
        let x = totals.usage[0].total / usual
        return x >= 1.15 ? String(format: "%.1f× your usual by now", x) : x <= 0.85 ? "\(Int((x * 100).rounded()))% of your usual by now" : "About your usual by now"
    }

    /// Local, cloud and the two together, for the chosen period.
    var bothSides: [(String, Double)] {
        guard readCloud, let c = s.cloud else { return [] }
        let local = s.totals.usage[period].total, cloud = c.usage[period].total
        return [("Local", local), ("Cloud", cloud), ("Combined", local + cloud)]
    }

    func totalCard(_ u: Usage) -> some View {
        func line(_ part: (String, Double), _ strong: Bool = false) -> some View {
            HStack { Text(part.0).foregroundStyle(strong ? .primary : .secondary); Spacer(); Text(short(part.1)).monospacedDigit() }.fontWeight(strong ? .semibold : nil)
        }
        return VStack(spacing: 4) {
            ForEach(breakdown(u), id: \.0) { line($0) }
            if !bothSides.isEmpty {
                Divider()
                ForEach(bothSides, id: \.0) { line($0, $0.0 == "Combined") }
            }
        }.font(.system(size: 11)).padding(10).frame(width: 190)
            .background(Color(nsColor: .windowBackgroundColor), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 12, style: .continuous).strokeBorder(.primary.opacity(0.12), lineWidth: 0.5))
            .shadow(color: .black.opacity(0.25), radius: 10, y: 4)
    }

    func openSettingsFile() {
        let url = URL(fileURLWithPath: configFile)
        try? FileManager.default.createDirectory(atPath: supportDir, withIntermediateDirectories: true)
        if !FileManager.default.fileExists(atPath: url.path) { try? Data("{\n}\n".utf8).write(to: url) }
        NSWorkspace.shared.open([url], withApplicationAt: URL(fileURLWithPath: "/System/Applications/TextEdit.app"), configuration: NSWorkspace.OpenConfiguration())
    }
}

