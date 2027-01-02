// Drives the real app for testing. Built only with -D TESTING (see CONTRIBUTING.md), never into a release.
import SwiftUI
import AppKit

@MainActor func drive(_ a: [String]) -> Bool {
    func value(_ flag: String) -> String? { a.firstIndex(of: flag).flatMap { a.count > $0 + 1 ? a[$0 + 1] : nil } }
    if let to = value("--keep") { openScript = { u in print("opens with", NSWorkspace.shared.urlForApplication(toOpen: u)?.lastPathComponent ?? "nothing"); return (try? FileManager.default.copyItem(at: u, to: URL(fileURLWithPath: to))) != nil } }
    if a.contains("--notes") { Notifier.send = { print("notification:", $0.title, "|", $0.body); fflush(stdout) } }
    if let key = value("--menu") { DispatchQueue.main.async { chooseInMenu(key) } }
    if let steps = value("--press"), let dir = value("--film") { Task { @MainActor in await film(steps, dir) }; return false }   // the real app goes on as usual
    if let n = value("--soak").flatMap(Double.init) { Task { @MainActor in await soak(n) }; return false }
    if a.contains("--odd"), let path = value("--render") { odd(path, dark: !a.contains("--light")); return true }
    guard a.contains("--window") || a.contains("--actions") else { return false }
    let app = NSApplication.shared, store = Store()
    app.setActivationPolicy(.accessory); store.start()
    if a.contains("--actions") {   // against pretend engines, in a pretend home folder
        precondition(home != String(cString: getpwuid(getuid()).pointee.pw_dir), "only in a pretend home: set CFFIXED_USER_HOME")
        Task { @MainActor in
            func wait(_ what: String, _ ok: () -> Bool) async { for _ in 0..<60 { if ok() { print("ok  ", what); return }; try? await Task.sleep(for: .milliseconds(250)) }; print("FAIL", what, store.s.phase, store.s.id, store.s.extra) }
            await wait("finds the model and sees it writing") { store.s.phase == .writing && store.s.speed > 0 }
            store.unload(); await wait("never unloads a model that is working") { !store.unloading && store.s.unload != nil }
            let before = store.s.extra
            await wait("savings count up while it writes") { store.s.extra > before }
            await wait("the finished answer replaces the estimate") { store.s.phase == .idle && store.s.extra == 0 && store.s.totals.usage[2].output > 0 }
            store.edit(store.s.id, name: "Renamed", equivalent: "openai/gpt-4o", uncensored: true)
            await wait("renaming works at once") { store.s.model == "Renamed" && store.s.uncensored && store.s.pricedAs["Renamed"] == "GPT-4o" }
            store.export { print($0.contains("Local,Renamed") ? "ok   export" : "FAIL export " + $0) }
            store.unload(); await wait("unloads an idle model") { !store.unloading && store.s.id.isEmpty }
            exit(0)
        }
        app.run(); return true
    }
    let w = NSWindow(contentRect: .init(x: 200, y: 200, width: 330, height: 600), styleMask: [.titled, .closable], backing: .buffered, defer: false)
    w.contentView = NSHostingView(rootView: Live(store: store)); w.orderFrontRegardless(); w.makeKey()
    if let dir = value("--shots") { app.appearance = NSAppearance(named: .aqua)   // what each window really looks like, then quit
        for k in [Kind.details, .models, .share, .welcome] { Windows.show(k, store) }
        DispatchQueue.main.asyncAfter(deadline: .now() + 7) {
            for w in app.windows { if let v = w.contentView, let r = v.bitmapImageRepForCachingDisplay(in: v.bounds) {
                v.cacheDisplay(in: v.bounds, to: r)
                let all = NSImage(size: v.bounds.size), dark = NSApp.effectiveAppearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
                all.lockFocus(); NSColor(white: dark ? 0.13 : 0.96, alpha: 1).setFill(); v.bounds.fill(); r.draw(in: v.bounds); all.unlockFocus()
                let out = NSBitmapImageRep(data: all.tiffRepresentation!)!
                try? out.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: dir + "/" + (w.identifier?.rawValue ?? "panel") + ".png"))
            } }
            exit(0)
        }
    }
    app.run(); return true
}

/// Chooses an item of the menu that opens next, as a click does. A menu holds up everything else while it is open, so this waits for it.
@MainActor func chooseInMenu(_ title: String) {
    NotificationCenter.default.addObserver(forName: NSMenu.didBeginTrackingNotification, object: nil, queue: nil) { n in
        let menu = n.object as! NSMenu
        print("menu", menu.items.map(\.title))
        let t = Timer(timeInterval: 0.3, repeats: false) { _ in
            if let i = menu.items.firstIndex(where: { $0.title.hasPrefix(title) }) { menu.cancelTracking(); menu.performActionForItem(at: i) } else { print("FAIL nothing called", title); menu.cancelTracking() }
        }
        RunLoop.main.add(t, forMode: .eventTracking)
    }
}

/// One of our own windows as it is on screen, glass and all.
@MainActor func picture(_ w: NSWindow) -> NSImage? {
    typealias Take = @convention(c) (CGRect, UInt32, UInt32, UInt32) -> Unmanaged<CGImage>?
    guard let f = dlsym(UnsafeMutableRawPointer(bitPattern: -2), "CGWindowListCreateImage") else { return nil }
    // Only this window, without its shadow, at full resolution
    guard let image = unsafeBitCast(f, to: Take.self)(.null, 8, UInt32(w.windowNumber), 1 | 8)?.takeRetainedValue() else { return nil }
    return NSImage(cgImage: image, size: w.frame.size)
}

private func kind(_ w: NSWindow) -> String { String(describing: type(of: w)) }
@MainActor private var panel: NSWindow? { NSApp.windows.first { kind($0).contains("MenuBarExtra") && $0.isVisible } }

/// Presses the menu bar icon the way the menu bar does since macOS 26. Private, so for testing only.
@MainActor func pressIcon() {
    func button(_ v: NSView) -> NSStatusBarButton? { v as? NSStatusBarButton ?? v.subviews.lazy.compactMap(button).first }
    guard let b = NSApp.windows.lazy.compactMap({ $0.contentView.flatMap(button) }).first else { return print("FAIL no menu bar icon") }
    (b.window!.value(forKey: "statusItem") as! NSObject).perform(NSSelectorFromString("_requestExpandedInterfaceSession"))
}

/// Where things are in the panel: from its top left, or from its bottom left if negative, as the parts between can come and go.
let places: [String: (x: Double, y: Double)] = ["Settings": (299, 32), "Local": (44, 73), "Cloud": (102, 73), "Today": (169, 73), "7 Days": (228, 73), "All": (287, 73), "Details": (38, -21), "Share": (86, -21), "Quit": (300, -21)]
@MainActor func spot(_ name: String, in w: NSWindow) -> NSPoint? {
    guard let p = places[name], let high = w.contentView?.bounds.height else { return nil }
    return NSPoint(x: p.x, y: p.y < 0 ? -p.y : high - p.y)
}
@MainActor func press(_ p: NSPoint, in w: NSWindow) {
    for t in [NSEvent.EventType.leftMouseDown, .leftMouseUp] {
        NSApp.postEvent(NSEvent.mouseEvent(with: t, location: p, modifierFlags: [], timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: w.windowNumber, context: nil, eventNumber: 0, clickCount: 1, pressure: t == .leftMouseDown ? 1 : 0)!, atStart: false)
    }
}

/// Memory as Activity Monitor counts it, in MB.
func footprint() -> Double {
    var info = task_vm_info_data_t(), n = mach_msg_type_number_t(MemoryLayout<task_vm_info_data_t>.size / MemoryLayout<natural_t>.size)
    let ok = withUnsafeMutablePointer(to: &info) { $0.withMemoryRebound(to: integer_t.self, capacity: Int(n)) { task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &n) } }
    return ok == KERN_SUCCESS ? Double(info.phys_footprint) / 1_048_576 : 0
}

/// Presses everything in the real panel, over and over, and says if something doesn't answer or memory grows.
@MainActor func soak(_ seconds: Double) async {
    try? await Task.sleep(for: .seconds(5))
    let d = UserDefaults.standard, began = Date()
    let steps: [(String, () -> Bool)] = [("Cloud", { d.string(forKey: "source") == "cloud" }), ("7 Days", { d.integer(forKey: "period") == 1 }), ("All", { d.integer(forKey: "period") == 2 }),
        ("Local", { d.string(forKey: "source") == "local" }), ("Today", { d.integer(forKey: "period") == 0 }), ("Settings", { true }), ("Cloud", { d.string(forKey: "source") == "local" }),   // behind the settings, so nothing happens
        ("Settings", { true }), ("Cloud", { d.string(forKey: "source") == "cloud" }),
        ("Details", { panel == nil && NSApp.windows.contains { $0.isVisible && $0.identifier?.rawValue == "localume.details" } }), ("Local", { d.string(forKey: "source") == "local" })]
    var pressed = 0, failed: [String: Int] = [:], heights: Set<Int> = [], marks: [Int] = []
    while Date().timeIntervalSince(began) < seconds {
        for (name, worked) in steps {
            if panel == nil { pressIcon(); try? await Task.sleep(for: .milliseconds(450)) }
            guard let w = panel, let p = spot(name, in: w) else { failed["the icon", default: 0] += 1; try? await Task.sleep(for: .milliseconds(300)); continue }
            press(p, in: w); pressed += 1
            try? await Task.sleep(for: .milliseconds(name == "Details" ? 600 : 300))
            if !worked() { failed[name, default: 0] += 1 }
            if let w = panel { heights.insert(Int(w.frame.height)) }
            if name == "Details" { Windows.close(.details); try? await Task.sleep(for: .milliseconds(300)) }
        }
        marks.append(Int(footprint()))
    }
    print("pressed", pressed, "failed", failed, "heights", heights.sorted(), "MB after each round", marks)
    exit(0)
}

/// Situations that are hard to come by, side by side in one picture.
@MainActor func odd(_ path: String, dark: Bool) {
    final class Fixed: UserDefaults { var own: [String: Any] = [:]; override func object(forKey k: String) -> Any? { own[k] } }   // nothing is saved
    let time = Date().timeIntervalSince1970, none = aggregate([]) { _ in 0 }
    func limit(_ tool: String, _ minutes: Double, _ used: Double, _ left: Double?, _ model: String = "") -> Limit { Limit(tool: tool, minutes: minutes, used: used, resets: left.map { time + $0 }, at: time, model: model) }
    var all: [(Snap, [String: Any])] = [(Snap(), [:])]                                    // just opened for the first time
    var s = Snap(); s.totals = none; s.freeRAM = 60; all.append((s, [:]))                 // nothing on this Mac at all
    s = demo(); s.model = ""; s.engine = ""; s.phase = .off; s.since = nil; s.totals = none; s.unload = nil; all.append((s, ["period": 1]))   // online only
    s = demo(); s.cloud = nil; s.limits = []; s.phase = .idle; s.since = nil; all.append((s, ["period": 2]))                                   // local only
    s = demo(); s.model = "Qwen3 Coder Next 480B Instruct"; s.uncensored = true; s.phase = .reading; s.engine = "llama.cpp"; s.waiting = 3; s.memory = 128; s.firstToken = 12.4; s.speed = 140
    s.tasks = ["Needs your OK · T3 Code: rewrite the billing importer so it handles refunds", "Hermes: nightly tidy"]
    s.limits = [limit("Claude Code", 300, 97, 240), limit("Claude Code", 10080, 84, 90000), limit("Claude Code", 10080, 12, 90000, "Fable"), limit("Codex", 300, 100, 4 * 3600 + 3540), limit("Codex", 10080, 0, nil)]
    all.append((s, ["source": "local", "period": 1]))                                     // everything at once
    s = demo(); s.model = ""; s.phase = .empty; s.engine = "oMLX"; s.since = nil; s.unload = nil; s.limits = [limit("Codex", 10080, 41, 500000)]
    all.append((s, ["source": "cloud", "period": 0]))                                     // one of the two says nothing about limits
    let names = ["Llama-4-Maverick-17B-128E-Instruct", "Qwen4-35B", "gpt-oss-120b", "Mistral-Large-3", "Gemma4-26B", "Phi-5"]
    s = demo(); s.totals = aggregate((0..<400).map { n in Record(time: time - Double(n) * 5000, model: names[n % 6], input: 90000, cached: 50000, output: 3000, requests: 2, seconds: 40) }) { _ in 0.4 }
    s.order = Collector.ranked(s.totals); all.append((s, ["source": "local", "period": 2]))   // many models
    let v = HStack(alignment: .top, spacing: 12) { ForEach(Array(all.enumerated()), id: \.offset) { _, x in
        let d = Fixed(); let _ = (d.own = x.1)
        Panel(s: x.0, live: false).background(dark ? Color(white: 0.13) : Color(white: 0.96)).defaultAppStorage(d)
    } }.padding(12).background(Color(white: 0.5))
    Main.write(v.environment(\.colorScheme, dark ? .dark : .light), to: path, scale: 1.5)
}

/// Opens the real menu bar panel, presses things in it, and films what happens after each: "name:x,y" measured from the panel's top left, or "name:@label".
/// "open" presses the menu bar icon instead.
@MainActor func film(_ steps: String, _ dir: String) async {
    try? await Task.sleep(for: .seconds(4))
    NSApp.appearance = NSAppearance(named: .aqua)
    for step in steps.split(separator: ";") {
        let parts = step.split(separator: ":"), name = String(parts[0]), at = parts.count > 1 ? parts[1].split(separator: ",").compactMap { Double($0) } : []
        let before = panel?.frame
        if name.hasPrefix("open") { pressIcon() }
        else if name.hasPrefix("wait") { try? await Task.sleep(for: .seconds(at.first ?? 1)) }
        else if let w = panel, let v = w.contentView, let p = parts.count > 1 && parts[1].hasPrefix("@") ? spot(String(parts[1].dropFirst()), in: w) : at.count == 2 ? NSPoint(x: at[0], y: v.bounds.height - at[1]) : nil {
            press(p, in: w)
        } else { print("FAIL", name, panel == nil ? "- the panel isn't open" : "- nothing by that name"); continue }
        // Ten frames over 0.9 seconds
        var shots: [NSImage] = [], frames: [NSRect] = []
        for _ in 0..<10 {
            try? await Task.sleep(for: .milliseconds(90))
            guard let w = panel, let i = picture(w) else { continue }
            shots.append(i); frames.append(w.frame)
        }
        var heights: [Int] = []; for f in [before].compactMap({ $0 }) + frames where heights.last != Int(f.height) { heights.append(Int(f.height)) }
        let tops = Set(frames.map { Int($0.maxY) })
        print(name.padding(toLength: 12, withPad: " ", startingAt: 0), "panel:", panel == nil ? "closed" : "open", "heights:", heights, "tops:", tops, "key:", NSApp.keyWindow.map(kind) ?? "-", "windows:", NSApp.windows.filter { $0.isVisible && !kind($0).contains("StatusBar") }.map(kind))
        guard !shots.isEmpty else { continue }
        let w = 200.0, high = shots.map { $0.size.height / $0.size.width * w }.max()!, sheet = NSImage(size: NSSize(width: w * 5, height: high * 2))
        sheet.lockFocus(); NSColor(white: 0.97, alpha: 1).setFill(); NSRect(origin: .zero, size: sheet.size).fill()
        for (n, i) in shots.enumerated() {
            let h = i.size.height / i.size.width * w
            i.draw(in: NSRect(x: Double(n % 5) * w, y: high * Double(2 - n / 5) - h, width: w, height: h))
        }
        sheet.unlockFocus()
        try? NSBitmapImageRep(data: sheet.tiffRepresentation!)!.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: dir + "/" + name + ".png"))
        try? await Task.sleep(for: .milliseconds(200))
    }
    exit(0)
}
