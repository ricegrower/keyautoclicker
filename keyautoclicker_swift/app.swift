import SwiftUI

let tag: Int64 = 0x4B4143  // marks our own events so they never trip the hotkey
let keys: [String: CGKeyCode] = [
    "a":0,"s":1,"d":2,"f":3,"h":4,"g":5,"z":6,"x":7,"c":8,"v":9,"b":11,"q":12,"w":13,"e":14,"r":15,"y":16,"t":17,
    "1":18,"2":19,"3":20,"4":21,"6":22,"5":23,"=":24,"9":25,"7":26,"8":28,"0":29,"]":30,"o":31,"u":32,"[":33,"i":34,"p":35,
    "l":37,"j":38,"'":39,"k":40,",":43,"/":44,"n":45,"m":46,".":47,"`":50,
    "enter":36,"tab":48,"space":49,"backspace":51,"esc":53,"cmd":55,"shift":56,"alt":58,"ctrl":59,
    "left":123,"right":124,"down":125,"up":126,
    "f1":122,"f2":120,"f3":99,"f4":118,"f5":96,"f6":97,"f7":98,"f8":100,"f9":101,"f10":109,"f11":103,"f12":111]
let buttons = ["Left", "Right", "Middle", "Mouse4", "Mouse5"]

struct Bind: Codable, Identifiable {
    var id = UUID()
    var on = true, isKey = false, hold = false
    var button = 0
    var key = "space", cps = "10.000", duty = "50.000"
    var rate: Double { min(max(Double(cps) ?? 10, 0.001), 500) }
    var share: Double { min(max(Double(duty) ?? 50, 0.001), 99.999) / 100 }
}
struct Config: Codable {
    var binds = [Bind()]
    var hotkey = "f6"
}

func send(_ b: Bind, _ down: Bool) {
    let e: CGEvent?
    if b.isKey {
        e = CGEvent(keyboardEventSource: nil, virtualKey: keys[b.key.lowercased()] ?? 49, keyDown: down)
    } else {
        let types: [CGEventType] = b.button == 0 ? [.leftMouseDown, .leftMouseUp]
            : b.button == 1 ? [.rightMouseDown, .rightMouseUp] : [.otherMouseDown, .otherMouseUp]
        let spot = CGEvent(source: nil)?.location ?? .zero
        e = CGEvent(mouseEventSource: nil, mouseType: types[down ? 0 : 1], mouseCursorPosition: spot,
                    mouseButton: b.button == 0 ? .left : b.button == 1 ? .right : .center)
        e?.setIntegerValueField(.mouseEventButtonNumber, value: Int64(b.button))
    }
    e?.setIntegerValueField(.eventSourceUserData, value: tag)
    e?.post(tap: .cghidEventTap)
}

final class Run: Thread {
    let binds: [Bind]
    private let lock = NSLock()
    private var n = 0
    let done = DispatchSemaphore(value: 0)
    var count: Int { lock.lock(); defer { lock.unlock() }; return n }
    init(_ binds: [Bind]) {
        self.binds = binds
        super.init()
        qualityOfService = .userInteractive
    }
    override func main() {
        let awake = ProcessInfo.processInfo.beginActivity(options: [.userInitiated, .latencyCritical], reason: "Clicking")
        let held = binds.filter { $0.hold }
        let clicks = binds.filter { !$0.hold }
        held.forEach { send($0, true) }
        let now = { ProcessInfo.processInfo.systemUptime }
        var next = clicks.map { _ in now() }
        var up = clicks.map { _ in Double.infinity }
        while !isCancelled {
            var due = Double.infinity
            for i in clicks.indices { due = min(due, next[i], up[i]) }
            let wait = due - now()
            if wait > 0.002 {
                Thread.sleep(forTimeInterval: min(wait - 0.0015, 0.05))
                continue
            }
            while now() < due {}
            for i in clicks.indices {
                let gap = 1 / clicks[i].rate
                if up[i] <= due {
                    send(clicks[i], false)
                    up[i] = .infinity
                }
                if next[i] <= due {
                    send(clicks[i], true)
                    lock.lock(); n += 1; lock.unlock()
                    up[i] = next[i] + gap * clicks[i].share
                    next[i] += gap
                    if next[i] < now() { next[i] = now() + gap }
                }
            }
        }
        for i in clicks.indices where up[i] < .infinity { send(clicks[i], false) }
        held.forEach { send($0, false) }
        ProcessInfo.processInfo.endActivity(awake)
        done.signal()
    }
}

func load<T: Decodable>(_ name: String, _ fallback: T) -> T {
    guard let d = UserDefaults.standard.data(forKey: name),
          let v = try? JSONDecoder().decode(T.self, from: d) else { return fallback }
    return v
}
func store<T: Encodable>(_ name: String, _ v: T) {
    UserDefaults.standard.set(try? JSONEncoder().encode(v), forKey: name)
}

final class Model: ObservableObject {
    @Published var cfg: Config = load("cfg", Config()) { didSet { store("cfg", cfg) } }
    @Published var presets: [String: Config] = load("presets", [:]) { didSet { store("presets", presets) } }
    @Published var running = false
    @Published var count = 0
    @Published var capturing = false
    private var run: Run?

    init() {
        _ = AXIsProcessTrustedWithOptions([kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary)
        let mask: NSEvent.EventTypeMask = [.keyDown, .leftMouseDown, .rightMouseDown, .otherMouseDown]
        NSEvent.addGlobalMonitorForEvents(matching: mask) { [weak self] e in _ = self?.handle(e, inApp: false) }
        NSEvent.addLocalMonitorForEvents(matching: mask) { [weak self] e in
            self?.handle(e, inApp: true) == true ? nil : e
        }
        Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            if let self, let r = self.run, self.count != r.count { self.count = r.count }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.willTerminateNotification, object: nil, queue: nil) { [weak self] _ in self?.stop() }
    }
    func handle(_ e: NSEvent, inApp: Bool) -> Bool {
        if e.cgEvent?.getIntegerValueField(.eventSourceUserData) == tag { return false }
        let name: String?
        if e.type == .keyDown {
            if e.isARepeat { return false }
            name = keys.first { $0.value == e.keyCode }?.key
        } else {
            name = e.buttonNumber < buttons.count ? "mouse " + buttons[e.buttonNumber] : nil
        }
        guard let name else { return false }
        if capturing {
            cfg.hotkey = name
            capturing = false
            return true
        }
        if inApp && (e.type != .keyDown || NSApp.keyWindow?.firstResponder is NSTextView) { return false }
        if name != cfg.hotkey { return false }
        toggle()
        return true
    }
    func toggle() {
        if running { stop(); return }
        count = 0
        run = Run(cfg.binds.enumerated().filter { $0.offset == 0 || $0.element.on }.map { $0.element })
        run?.start()
        running = true
    }
    func stop() {
        guard let r = run else { return }
        r.cancel()
        _ = r.done.wait(timeout: .now() + 0.5)
        count = r.count
        run = nil
        running = false
    }
}

struct Row: View {
    @Binding var b: Bind
    var body: some View {
        Picker("Target", selection: $b.isKey) { Text("Mouse").tag(false); Text("Keyboard").tag(true) }
        if b.isKey {
            TextField("Key", text: $b.key)
        } else {
            Picker("Button", selection: $b.button) { ForEach(0..<5, id: \.self) { Text(buttons[$0]).tag($0) } }
        }
        Picker("Mode", selection: $b.hold) { Text("Click").tag(false); Text("Hold").tag(true) }
        TextField("Clicks per second", text: $b.cps)
        TextField("Duty cycle %", text: $b.duty)
    }
}

struct Content: View {
    @StateObject var m = Model()
    @State var name = ""
    @State var asking = false
    var body: some View {
        Form {
            ForEach($m.cfg.binds) { $b in
                Section {
                    if b.id != m.cfg.binds.first?.id { Toggle("On", isOn: $b.on) }
                    Row(b: $b)
                    if b.id != m.cfg.binds.first?.id {
                        Button("Remove") { m.cfg.binds.removeAll { $0.id == b.id } }
                    }
                }
            }
            Button("+ Add Bind") { m.cfg.binds.append(Bind()) }
            Section("Presets") {
                TextField("Name", text: $name)
                Menu("Load") {
                    ForEach(m.presets.keys.sorted(), id: \.self) { k in
                        Button(k) { name = k; m.cfg = m.presets[k]! }
                    }
                }
                HStack {
                    Button(m.presets[name] == nil ? "Save" : "Overwrite") { m.presets[name] = m.cfg }.disabled(name.isEmpty)
                    Button("Delete") { asking = true }.disabled(m.presets[name] == nil)
                }
            }
            Section {
                Button(m.capturing ? "Press a key or click..." : "Hotkey: \(m.cfg.hotkey.uppercased())") { m.capturing = true }
                Button(m.running ? "Stop" : "Start") { m.toggle() }
                Text("\(m.running ? "Running" : "Stopped")   Clicks: \(m.count)")
            }
        }
        .formStyle(.grouped)
        .frame(width: 340, height: 620)
        .confirmationDialog("Delete \(name)?", isPresented: $asking) {
            Button("Delete", role: .destructive) { m.presets[name] = nil }
        }
    }
}

@main struct KeyAutoClicker: App {
    var body: some Scene {
        Window("keyautoclicker", id: "main") { Content() }.windowResizability(.contentSize)
    }
}
