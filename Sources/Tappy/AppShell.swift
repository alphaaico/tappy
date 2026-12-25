import AppKit
import AVFoundation
import Carbon.HIToolbox
import Combine
import SwiftUI

/// The shortcut that works in every app.
@MainActor
final class HotKey {
    static let shared = HotKey()
    static let choices: [(name: String, key: Int, modifiers: Int)] = [
        ("⌃ Space", kVK_Space, controlKey), ("⌃⌥ Space", kVK_Space, controlKey | optionKey), ("⌥ Space", kVK_Space, optionKey), ("⇧⌘ Space", kVK_Space, shiftKey | cmdKey), ("F6", kVK_F6, 0),
    ]
    var pressed: () -> Void = {}, released: () -> Void = {}
    /// Esc belongs to Tappy only while it works or listens, so it can always be stopped.
    var escaped: () -> Void = {}
    private var escape: EventHotKeyRef?
    func watchEscape(_ on: Bool) {
        guard on != (escape != nil) else { return }
        if on { RegisterEventHotKey(UInt32(kVK_Escape), 0, EventHotKeyID(signature: 0x54415050, id: 2), GetApplicationEventTarget(), 0, &escape) }
        else if let escape { UnregisterEventHotKey(escape); self.escape = nil }
    }
    private(set) var works = true
    private var reference: EventHotKeyRef?
    private var installed = false

    func register() {
        if !installed {
            installed = true
            var events = [EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed)),
                          EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyReleased))]
            InstallEventHandler(GetApplicationEventTarget(), { _, event, _ in
                let down = GetEventKind(event) == UInt32(kEventHotKeyPressed)
                var id = EventHotKeyID()
                GetEventParameter(event, EventParamName(kEventParamDirectObject), EventParamType(typeEventHotKeyID), nil, MemoryLayout<EventHotKeyID>.size, nil, &id)
                if id.id == 2 { if down { MainActor.assumeIsolated { HotKey.shared.escaped() } }; return noErr }
                MainActor.assumeIsolated { down ? HotKey.shared.pressed() : HotKey.shared.released() }
                return noErr
            }, events.count, &events, nil, nil)
        }
        if let reference { UnregisterEventHotKey(reference) }
        reference = nil
        let index = UserDefaults.standard.integer(forKey: "hotkey")
        let choice = Self.choices.indices.contains(index) ? Self.choices[index] : Self.choices[0]
        works = RegisterEventHotKey(UInt32(choice.key), UInt32(choice.modifiers), EventHotKeyID(signature: 0x54415050, id: 1), GetApplicationEventTarget(), 0, &reference) == noErr
    }
}

/// Floats over other apps without taking their place in front.
final class BarPanel: NSPanel {
    var takesKeys = true
    override var canBecomeKey: Bool { takesKeys }
    override var canBecomeMain: Bool { false }
    // The clear margin around the bar may reach under the menu bar.
    override func constrainFrameRect(_ frame: NSRect, to screen: NSScreen?) -> NSRect { frame }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSWindowDelegate, NSMenuDelegate {
    private var bar: BarPanel!
    /// Where Tappy's cursor sets out from.
    var barMiddle: NSPoint? { bar.flatMap { $0.isVisible ? NSPoint(x: $0.frame.midX, y: $0.frame.midY) : nil } }
    private var window: NSWindow?
    private var status: NSStatusItem!
    private var pressedAt = Date.distantPast
    private let tappy = Operator.shared
    private var following = Set<AnyCancellable>()
    private var watchers: [Any] = []
    private var hiding: Task<Void, Never>?
    private var lastState = ""

    func applicationDidFinishLaunching(_ note: Notification) {
        NSApp.appearance = NSAppearance(named: .aqua)
        makeMenu(); makeStatus(); makeBar()
        Engine.shared.watchMemory { [tappy] in tappy.busy || tappy.voice.listening }
        HotKey.shared.pressed = { [weak self] in self?.shortcut(down: true) }
        HotKey.shared.released = { [weak self] in self?.shortcut(down: false) }
        HotKey.shared.escaped = { [weak self] in self?.tappy.stop() }
        HotKey.shared.register()
        watchHands()
        // macOS only passes on key presses once Accessibility is on.
        Access.shared.$control.removeDuplicates().dropFirst().sink { [weak self] on in if on { DispatchQueue.main.async { self?.watchHands() } } }.store(in: &following)
        Hands.passThrough = { [weak self] on in self?.bar.ignoresMouseEvents = on }
        followState()
        tappy.awoke = { [weak self] in self?.appear() }
        tappy.willAct = { [weak self] in self?.letGo() }
        Engine.shared.refresh(); Access.shared.check()
        var parts = Set<Startup.Part>()
        if Engine.shared.phase == .asleep { parts.insert(.model); if Whisper.on, Whisper.installed { parts.insert(.whisper) } }
        if Parakeet.chosen, Parakeet.installed { parts.insert(.ears) }
        Startup.shared.begin(parts)
        if Engine.shared.phase == .asleep { Task { try? await Engine.shared.wake() }; Task { await Whisper.shared.prepare(); Startup.shared.finish(.whisper) } }
        Task {
            defer { Startup.shared.finish(.ears) }
            // Apple's recognizer listens until Parakeet is ready.
            if Parakeet.chosen, Parakeet.suits(await Voice.locale()) {
                do { try await Parakeet.shared.prepare(download: Engine.shared.phase != .missing) } catch { Log.write("Parakeet: \(error.localizedDescription)") }
                if tappy.voice.standby { tappy.voice.cancel() }
            }
        }
        waitForName()
        showBar(focus: false)
        let saved = UserDefaults.standard
        // Someone who set Tappy up before these steps existed isn't sent through them.
        if saved.object(forKey: "guided") == nil, saved.bool(forKey: "opened"), Access.shared.control, Access.shared.microphone { saved.set(true, forKey: "guided") }
        if !saved.bool(forKey: "guided") || !Access.shared.control || !Access.shared.microphone || Engine.shared.phase == .missing || !UserDefaults.standard.bool(forKey: "opened") { showMain() }
        UserDefaults.standard.set(true, forKey: "opened")
        // macOS lists an app under Accessibility only after it has asked.
        // The first steps ask when they get there, with the reason next to it.
        if saved.bool(forKey: "guided"), !Access.shared.control, !UserDefaults.standard.bool(forKey: "askedControl") {
            UserDefaults.standard.set(true, forKey: "askedControl"); Access.shared.register()
        }
    }
    func applicationShouldHandleReopen(_ app: NSApplication, hasVisibleWindows: Bool) -> Bool { showMain(); return true }
    func applicationShouldTerminateAfterLastWindowClosed(_ app: NSApplication) -> Bool { false }
    func applicationWillTerminate(_ note: Notification) { Memory.shared.write(); Engine.shared.stop() }

    private func waitForName() {
        tappy.standBy()
        Access.shared.$microphone.removeDuplicates().dropFirst().sink { [weak self] on in if on { DispatchQueue.main.async { self?.tappy.standBy() } } }.store(in: &following)
        NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange, object: tappy.voice.engine, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.tappy.voice.microphoneChanged() } }
        let system = DistributedNotificationCenter.default()
        for (name, on) in [("com.apple.screenIsLocked", false), ("com.apple.screenIsUnlocked", true)] {
            system.addObserver(forName: .init(name), object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.tappy.mayWait = on } }
        }
        for (name, on) in [(NSWorkspace.willSleepNotification, false), (NSWorkspace.didWakeNotification, true)] {
            // After sleep, a locked screen still counts as locked.
            NSWorkspace.shared.notificationCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in MainActor.assumeIsolated { self?.tappy.mayWait = on && !AppDelegate.locked } }
        }
        tappy.voice.$standby.combineLatest(tappy.voice.$listening).receive(on: DispatchQueue.main).sink { [weak self] waiting, _ in
            self?.status.button?.toolTip = Startup.shared.active ? "Tappy is starting" : waiting ? "Tappy is waiting for “Hey Tappy”" : "Tappy"
        }.store(in: &following)
    }
    private static var locked: Bool { (CGSessionCopyCurrentDictionary() as? [String: Any])?["CGSSessionScreenIsLocked"] as? Bool ?? false }

    /// The person at the Mac always wins. Esc stops Tappy, typing stops it
    /// from typing, and a click makes it wait a moment.
    private func watchHands() {
        watchers.forEach(NSEvent.removeMonitor); watchers = []
        let watcher = NSEvent.addGlobalMonitorForEvents(matching: [.keyDown, .leftMouseDown, .rightMouseDown, .scrollWheel]) { [weak self] event in
            // Tappy's own input carries a mark.
            guard event.cgEvent?.getIntegerValueField(.eventSourceUserData) != Hands.mark else { return }
            MainActor.assumeIsolated {
                guard let self else { return }
                if event.type == .keyDown, event.keyCode == UInt16(kVK_Escape) {
                    if self.tappy.busy || self.tappy.voice.listening { self.tappy.stop() }
                    return
                }
                Hands.lastTouch = Date()
                if event.type == .keyDown, Hands.typing, !self.tappy.dictating { self.tappy.giveWay() }
            }
        }
        if let watcher { watchers.append(watcher) }
    }

    private func followState() {
        tappy.objectWillChange.merge(with: tappy.voice.objectWillChange, Startup.shared.objectWillChange)
            // At a steady pace. Waiting for a quiet moment would wait for as long as someone talks.
            .throttle(for: .milliseconds(100), scheduler: DispatchQueue.main, latest: true).receive(on: DispatchQueue.main).sink { [weak self] in self?.tidy() }.store(in: &following)
    }

    /// The real bar on its own, for checking how it opens and closes.
    func barForChecks() -> NSPanel {
        makeBar()
        tappy.awoke = { [weak self] in self?.appear() }
        followState()
        showBar(focus: false)
        return bar
    }

    private func shortcut(down: Bool) {
        if down {
            Access.shared.check()
            showBar(focus: false)
            if tappy.followingUp, tappy.voice.listening, tappy.voice.words.isEmpty { pressedAt = Date(); tappy.listen(held: true); return }
            if tappy.voice.listening { Task { await tappy.voice.end() }; pressedAt = .distantPast; return }
            // “No, the other one”: speaking again replaces what it was doing.
            if tappy.busy && tappy.mode != .asking { tappy.interrupt() }
            pressedAt = Date()
            tappy.listen(held: true)
        } else {
            // A long press was “hold to talk”. A tap keeps listening until a pause.
            let wasHeld = Date().timeIntervalSince(pressedAt) > 0.5
            tappy.voice.held = false
            if wasHeld && pressedAt != .distantPast { Task { await tappy.voice.end() } }
        }
    }

    // MARK: The bar

    private func makeBar() {
        let host = NSHostingView(rootView: BarView(openMain: { [weak self] in self?.showMain() }, hide: { [weak self] in self?.bar.orderOut(nil) }, resized: { [weak self] size in
            // Resizing inside SwiftUI's own layout pass isn't allowed.
            DispatchQueue.main.async { self?.fit(size) }
        }))
        host.sizingOptions = [.intrinsicContentSize]
        bar = BarPanel(contentRect: .zero, styleMask: [.borderless, .nonactivatingPanel], backing: .buffered, defer: false)
        bar.contentView = host
        bar.isOpaque = false; bar.backgroundColor = .clear; bar.hasShadow = false
        bar.level = .floating; bar.hidesOnDeactivate = false; bar.isMovableByWindowBackground = true
        bar.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .ignoresCycle]
        bar.becomesKeyOnlyIfNeeded = true
        // Remember where the user dragged it: the middle, and the edge that stays still.
        NotificationCenter.default.addObserver(forName: NSWindow.didMoveNotification, object: bar, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self, !self.placing { UserDefaults.standard.set([self.bar.frame.midX, self.atTop ? self.bar.frame.maxY : self.bar.frame.minY], forKey: "barAnchor") } }
        }
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification, object: nil, queue: .main) { [weak self] _ in
            MainActor.assumeIsolated { if let self, self.bar.isVisible { self.place(self.bar.frame.size) } }
        }
    }
    private var placing = false
    /// At the top it opens downwards, clear of the chat boxes most apps keep at the bottom.
    private var atTop: Bool { UserDefaults.standard.string(forKey: "barEdge") != "bottom" }

    /// Puts the bar back in the middle of its edge.
    func resetPlace() {
        UserDefaults.standard.removeObject(forKey: "barAnchor")
        place(bar.frame.size); showBar(focus: false)
    }
    private func fit(_ size: CGSize) {
        guard abs(size.height - bar.frame.height) > 0.5 || abs(size.width - bar.frame.width) > 0.5 else { return }
        place(size)
    }
    private func place(_ size: NSSize) {
        placing = true; defer { placing = false }
        let margin = BarView.margin, gap: CGFloat = 7
        let saved = (UserDefaults.standard.array(forKey: "barAnchor") as? [Double]).flatMap { $0.count == 2 ? $0 : nil }
        let inside: CGFloat = atTop ? -margin - 4 : margin + 4
        let home = saved.flatMap { saved in NSScreen.screens.first { $0.frame.contains(CGPoint(x: saved[0], y: saved[1] + inside)) } }
        let area = (home ?? NSScreen.main ?? NSScreen.screens.first)?.visibleFrame ?? .zero
        let place = home == nil ? nil : saved
        let middle = place?[0] ?? area.midX
        let x = min(max(middle - size.width / 2, area.minX - margin), area.maxX - size.width + margin)
        let wanted = atTop ? (place?[1] ?? area.maxY + margin - gap) - size.height : place?[1] ?? area.minY - margin + gap
        let y = min(max(wanted, area.minY - margin), area.maxY - size.height + margin)
        bar.setFrame(NSRect(x: x, y: y, width: size.width, height: size.height), display: true)
    }

    /// Hides the bar once there's nothing left to do or read.
    private func tidy() {
        let resting: Double?
        switch tappy.mode {
        case .idle: resting = tappy.voice.listening || tappy.voice.transcribing || tappy.followingUp || Startup.shared.active ? nil : 4
        case .answer(let said, let worked): resting = BarView.isShort(said, worked) ? 2.5 : max(7, Double(said.count) / 12)
        default: resting = nil
        }
        HotKey.shared.watchEscape(tappy.busy || tappy.voice.listening && !(tappy.followingUp && tappy.voice.words.isEmpty))
        let state = "\(tappy.mode) \(tappy.voice.listening) \(tappy.voice.transcribing) \(tappy.followingUp) \(Startup.shared.active)"
        guard state != lastState else { return }
        lastState = state
        hiding?.cancel()
        if tappy.busy || tappy.voice.listening || tappy.followingUp { showBar(focus: false) }
        guard let resting else { return }
        let hides = UserDefaults.standard.object(forKey: "hideBar") as? Bool ?? true
        hiding = Task { [weak self] in
            repeat { try? await Task.sleep(for: .seconds(resting)) } while !Task.isCancelled && self.map { $0.bar.isKeyWindow || $0.bar.frame.insetBy(dx: 20, dy: 20).contains(NSEvent.mouseLocation) } ?? false
            guard !Task.isCancelled, let self else { return }
            // The answer goes, but the conversation stays open.
            if self.tappy.followingUp { self.tappy.settle(); return }
            self.tappy.dismiss(); if hides { self.bar.orderOut(nil) }
        }
    }
    /// Puts an example in the bar, ready to change. Nothing runs until Return.
    func tryOut(_ words: String) {
        if tappy.busy { return }
        tappy.dismiss(); showBar(focus: true); tappy.draft = words
    }
    /// The name was heard: the bar first, before the sound.
    private func appear() {
        hiding?.cancel(); lastState = ""
        showBar(focus: false)
    }
    func showBar(focus: Bool) {
        if !bar.isVisible, let size = bar.contentView?.fittingSize { lastState = ""; place(size); DispatchQueue.main.async { self.tidy() } }
        bar.takesKeys = true
        bar.orderFrontRegardless()
        if focus { bar.makeKey() }
    }
    /// Gives the keyboard back to the app underneath before Tappy types.
    private func letGo() {
        guard bar.isKeyWindow else { return }
        bar.takesKeys = false
        bar.orderOut(nil); bar.orderFrontRegardless()
        bar.takesKeys = true
    }

    // MARK: Window and menus

    @objc func showMain() {
        if window == nil {
            let made = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 960, height: 760), styleMask: [.titled, .closable, .miniaturizable, .resizable, .fullSizeContentView], backing: .buffered, defer: false)
            made.title = "Tappy"; made.titleVisibility = .hidden; made.titlebarAppearsTransparent = true
            made.isReleasedWhenClosed = false; made.backgroundColor = NSColor(Look.page)
            // An empty toolbar gives the window its rounder corners and moves the three buttons inwards.
            made.toolbar = NSToolbar(); made.toolbarStyle = .unified
            made.contentView = NSHostingView(rootView: MainView()); made.delegate = self
            made.center(); window = made
        }
        NSApp.setActivationPolicy(.regular)
        // The Dock keeps an old picture of an app that was updated in place.
        // It only takes a new one once Tappy's place in the Dock is there.
        Task {
            try? await Task.sleep(for: .milliseconds(700))
            let icon = NSWorkspace.shared.icon(forFile: Bundle.main.bundlePath)
            NSApp.applicationIconImage = NSImage(size: NSSize(width: 512, height: 512), flipped: false) { icon.draw(in: $0); return true }
        }
        NSApp.activate()
        window?.makeKeyAndOrderFront(nil)
    }
    // Without its window Tappy is only a bar and a menu, with no Dock icon.
    func windowWillClose(_ note: Notification) { NSApp.setActivationPolicy(.accessory) }

    private func makeStatus() {
        status = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        let renderer = ImageRenderer(content: Glyph().frame(width: 18, height: 18))
        renderer.scale = 2
        let image = renderer.nsImage; image?.isTemplate = true
        status.button?.image = image; status.button?.toolTip = "Tappy"; status.button?.setAccessibilityLabel("Tappy")
        let menu = NSMenu()
        for (title, action, key) in [("Speak", #selector(speak), ""), ("Type a request", #selector(typeRequest), ""), ("Start dictation", #selector(dictate), ""), ("New conversation", #selector(newChat), ""), ("Listen for “Hey Tappy”", #selector(toggleWake), ""), ("-", nil, ""), ("Show or hide the bar", #selector(toggleBar), ""), ("Open Tappy", #selector(showMain), ""), ("-", nil, ""), ("Quit Tappy", #selector(NSApplication.terminate(_:)), "q")] as [(String, Selector?, String)] {
            if title == "-" { menu.addItem(.separator()); continue }
            let item = NSMenuItem(title: title, action: action, keyEquivalent: key)
            item.target = action == #selector(NSApplication.terminate(_:)) ? NSApp : self
            menu.addItem(item)
        }
        menu.delegate = self
        status.menu = menu
    }
    func menuNeedsUpdate(_ menu: NSMenu) { menu.items.first { $0.action == #selector(toggleWake) }?.state = Wake.on ? .on : .off }
    @objc private func toggleWake() { UserDefaults.standard.set(!Wake.on, forKey: "wake"); tappy.wakeChanged() }
    @objc private func speak() { showBar(focus: false); tappy.listen() }
    @objc private func dictate() { showBar(focus: false); tappy.run("start dictation") }
    @objc private func newChat() { showBar(focus: false); tappy.run("new conversation") }
    @objc private func typeRequest() { showBar(focus: true) }
    @objc private func toggleBar() { bar.isVisible ? bar.orderOut(nil) : showBar(focus: false) }

    /// Copy, paste and undo only work in text fields when a menu offers them.
    private func makeMenu() {
        let main = NSMenu()
        func add(_ title: String, _ items: [(String, Selector, String)]) {
            let item = NSMenuItem(), menu = NSMenu(title: title)
            for (name, action, key) in items { menu.addItem(NSMenuItem(title: name, action: action, keyEquivalent: key)) }
            item.submenu = menu; main.addItem(item)
        }
        add("Tappy", [("Hide Tappy", #selector(NSApplication.hide(_:)), "h"), ("Quit Tappy", #selector(NSApplication.terminate(_:)), "q")])
        add("Edit", [("Undo", Selector(("undo:")), "z"), ("Redo", Selector(("redo:")), "Z"), ("Cut", #selector(NSText.cut(_:)), "x"), ("Copy", #selector(NSText.copy(_:)), "c"), ("Paste", #selector(NSText.paste(_:)), "v"), ("Select All", #selector(NSText.selectAll(_:)), "a")])
        add("Window", [("Close", #selector(NSWindow.performClose(_:)), "w"), ("Minimize", #selector(NSWindow.performMiniaturize(_:)), "m")])
        NSApp.mainMenu = main
    }
}
