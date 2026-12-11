import AppKit
import Carbon.HIToolbox
import IOKit.hid
import IOKit.pwr_mgt

let releasesRepo = "jdogbaz19/night-owl"
let crashEmail = "brawleydevelopments@gmail.com"

// "v1.2" vs "1.10": numeric compare, so 1.10 is newer than 1.9.
func isNewer(_ tag: String, than current: String) -> Bool {
    let t = tag.hasPrefix("v") ? String(tag.dropFirst()) : tag
    return t.compare(current, options: .numeric) == .orderedDescending
}

func carbonModifiers(_ flags: NSEvent.ModifierFlags) -> UInt32 {
    var m = 0
    if flags.contains(.command) { m |= cmdKey }
    if flags.contains(.option) { m |= optionKey }
    if flags.contains(.control) { m |= controlKey }
    if flags.contains(.shift) { m |= shiftKey }
    return UInt32(m)
}

func keyLabel(_ e: NSEvent) -> String {
    let named: [Int: String] = [
        kVK_Escape: "Esc", kVK_Space: "Space", kVK_Return: "Return", kVK_Tab: "Tab", kVK_Delete: "Delete",
        kVK_LeftArrow: "←", kVK_RightArrow: "→", kVK_UpArrow: "↑", kVK_DownArrow: "↓",
        kVK_F1: "F1", kVK_F2: "F2", kVK_F3: "F3", kVK_F4: "F4", kVK_F5: "F5", kVK_F6: "F6",
        kVK_F7: "F7", kVK_F8: "F8", kVK_F9: "F9", kVK_F10: "F10", kVK_F11: "F11", kVK_F12: "F12",
        kVK_F13: "F13", kVK_F14: "F14", kVK_F15: "F15", kVK_F16: "F16", kVK_F17: "F17", kVK_F18: "F18", kVK_F19: "F19",
    ]
    var s = ""
    if e.modifierFlags.contains(.control) { s += "⌃" }
    if e.modifierFlags.contains(.option) { s += "⌥" }
    if e.modifierFlags.contains(.shift) { s += "⇧" }
    if e.modifierFlags.contains(.command) { s += "⌘" }
    return s + (named[Int(e.keyCode)] ?? e.charactersIgnoringModifiers?.uppercased() ?? "key \(e.keyCode)")
}

func onlineDisplays() -> [CGDirectDisplayID] {
    var ids = [CGDirectDisplayID](repeating: 0, count: 16)
    var count: UInt32 = 0
    CGGetOnlineDisplayList(16, &ids, &count)
    return Array(ids.prefix(Int(count)))
}

// Private macOS call: cuts the signal so a monitor goes into standby. nil if a macOS update removes it.
private typealias SetEnabledFn = @convention(c) (CGDisplayConfigRef?, CGDirectDisplayID, Bool) -> CGError
private let setDisplayEnabled: SetEnabledFn? = {
    let lib = dlopen("/System/Library/PrivateFrameworks/SkyLight.framework/SkyLight", RTLD_NOW)
    return dlsym(lib, "SLSConfigureDisplayEnabled").map { unsafeBitCast($0, to: SetEnabledFn.self) }
}()

func setDisplay(_ id: CGDirectDisplayID, enabled: Bool) -> Bool {
    var config: CGDisplayConfigRef?
    guard let setDisplayEnabled, CGBeginDisplayConfiguration(&config) == .success else { return false }
    guard setDisplayEnabled(config, id, enabled) == .success else {
        CGCancelDisplayConfiguration(config)
        return false
    }
    // Tested: macOS does not undo this when the app dies, not even with .forAppOnly. The guard process does.
    return CGCompleteDisplayConfiguration(config, .forSession) == .success
}

// Private macOS calls for the keyboard backlight.
@objc private protocol KeyboardClient {
    @objc(copyKeyboardBacklightIDs) func copyKeyboardBacklightIDs() -> [NSNumber]?
    @objc(brightnessForKeyboard:) func brightness(_ id: UInt64) -> Float
    @objc(setBrightness:forKeyboard:) func setBrightness(_ level: Float, _ id: UInt64) -> Bool
    @objc(isAutoBrightnessEnabledForKeyboard:) func isAuto(_ id: UInt64) -> Bool
    @objc(enableAutoBrightness:forKeyboard:) func setAuto(_ on: Bool, _ id: UInt64) -> Bool
    @objc(suspendIdleDimming:forKeyboard:) func suspendDimming(_ on: Bool, _ id: UInt64) -> Bool
}

// nil if a macOS update removes or renames these; the keyboard light is then left alone.
private let keyboard: KeyboardClient? = {
    _ = dlopen("/System/Library/PrivateFrameworks/CoreBrightness.framework/CoreBrightness", RTLD_NOW)
    guard let type = NSClassFromString("KeyboardBrightnessClient") as? NSObject.Type else { return nil }
    let client = type.init()
    let needed = ["copyKeyboardBacklightIDs", "brightnessForKeyboard:", "setBrightness:forKeyboard:",
                  "isAutoBrightnessEnabledForKeyboard:", "enableAutoBrightness:forKeyboard:", "suspendIdleDimming:forKeyboard:"]
    guard needed.allSatisfy({ client.responds(to: NSSelectorFromString($0)) }) else { return nil }
    return unsafeBitCast(client, to: KeyboardClient.self)
}()

private let keyboardKey = "keyboardBeforeBlackout"

// Logitech HID++ "set backlight" from "get backlight". 0xFF = keep the effect.
// The level must be passed in: a switched-off keyboard reports 0.
func logiBacklightWrite(_ c: [UInt8], on: Bool, level: UInt8) -> [UInt8] {
    [on ? 1 : 0, c[1], 0xFF, level] + c[6..<12]
}

// Switches the backlight of Logitech keyboards on a Bolt or Unifying USB receiver. Returns the old level of one it changed, or nil if none.
// shortcut: receiver only; a keyboard paired straight over Bluetooth is left alone until someone needs that.
func setLogiBacklight(on: Bool, level: UInt8 = 0) -> UInt8? {
    let manager = IOHIDManagerCreate(kCFAllocatorDefault, 0)
    IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: 0x46d, kIOHIDPrimaryUsagePageKey: 0xFF00] as CFDictionary)
    let receivers = (IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice>) ?? []
    let mode = CFRunLoopMode("NightOwlHID" as CFString)  // private mode: no other events run while we wait
    let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: 64)
    defer { buffer.deallocate() }
    var old: UInt8?
    for receiver in receivers where IOHIDDeviceOpen(receiver, 0) == kIOReturnSuccess {
        var reply: [UInt8] = []
        var want: [UInt8] = []
        var answer: [UInt8]?
        withUnsafeMutablePointer(to: &reply) { box in
            IOHIDDeviceRegisterInputReportCallback(receiver, buffer, 64, { box, _, _, _, _, bytes, count in
                box!.assumingMemoryBound(to: [UInt8].self).pointee = Array(UnsafeBufferPointer(start: bytes, count: count))
            }, box)
            IOHIDDeviceScheduleWithRunLoop(receiver, CFRunLoopGetCurrent(), mode.rawValue)
            func call(_ slot: UInt8, _ feature: UInt8, _ function: UInt8, _ params: [UInt8] = []) -> [UInt8]? {
                want = [0x11, slot, feature, function << 4 | 0x0A]
                var message = want + params
                message += [UInt8](repeating: 0, count: 20 - message.count)
                box.pointee = []
                answer = nil
                guard IOHIDDeviceSetReport(receiver, kIOHIDReportTypeOutput, 0x11, message, message.count) == kIOReturnSuccess else { return nil }
                let end = Date().addingTimeInterval(1)
                while answer == nil && Date() < end {
                    CFRunLoopRunInMode(mode, 0.05, true)
                    let r = box.pointee
                    if r.count > 4 && r[1] == slot {
                        if r[2] == feature && r[3] == want[3] { answer = Array(r[4...]) }
                        if r[2] == 0x8F || r[2] == 0xFF { break }  // empty slot or error
                    }
                }
                return answer
            }
            for slot in UInt8(1)...6 {
                // Ask where feature 0x1982 (backlight) lives; 0 means this device has none.
                // Silence (not an error reply) can be a dozing keyboard, so ask twice.
                var found = call(slot, 0, 0, [0x19, 0x82])
                if found == nil && box.pointee.isEmpty { found = call(slot, 0, 0, [0x19, 0x82]) }
                guard let index = found?.first, index != 0,
                      let config = call(slot, index, 0), config.count >= 12, (config[0] != 0) != on else { continue }
                if call(slot, index, 1, logiBacklightWrite(config, on: on, level: on ? level : config[5])) != nil { old = config[5] }
            }
            IOHIDDeviceUnscheduleFromRunLoop(receiver, CFRunLoopGetCurrent(), mode.rawValue)
        }
        IOHIDDeviceClose(receiver, 0)
    }
    return old
}

private let logiKey = "logiLevelBeforeBlackout"  // shortcut: one level for all Logitech keyboards

// macOS keeps these changes after the app dies, so the old values go to disk first.
func darkenKeyboard() {
    // The saved level stays until a restore works, so a sleeping keyboard is retried next time.
    if let level = setLogiBacklight(on: false) { UserDefaults.standard.set(Int(level), forKey: logiKey) }
    guard let keyboard, let ids = keyboard.copyKeyboardBacklightIDs() else { return }
    var saved: [String: [NSNumber]] = [:]
    for id in ids.map(\.uint64Value) {
        _ = keyboard.suspendDimming(true, id)  // read the real level, not the idle-dimmed one
        saved["\(id)"] = [NSNumber(value: keyboard.brightness(id)), NSNumber(value: keyboard.isAuto(id))]
        UserDefaults.standard.set(saved, forKey: keyboardKey)
        _ = keyboard.setAuto(false, id)  // or the light sensor turns it back on
        _ = keyboard.setBrightness(0, id)
        _ = keyboard.suspendDimming(false, id)
    }
}

// Does nothing if there is nothing saved, so it is safe to call more than once.
func restoreKeyboard() {
    if let level = UserDefaults.standard.object(forKey: logiKey) as? Int,
       setLogiBacklight(on: true, level: UInt8(clamping: level)) != nil {
        UserDefaults.standard.removeObject(forKey: logiKey)
    }
    guard let keyboard,
          let saved = UserDefaults.standard.dictionary(forKey: keyboardKey) as? [String: [NSNumber]] else { return }
    for (key, old) in saved {
        guard let id = UInt64(key), old.count == 2 else { continue }
        _ = keyboard.suspendDimming(true, id)
        _ = keyboard.setBrightness(old[0].floatValue, id)
        _ = keyboard.setAuto(old[1].boolValue, id)
        _ = keyboard.suspendDimming(false, id)
    }
    UserDefaults.standard.removeObject(forKey: keyboardKey)
}

// Second copy of this program that outlives a crash or force quit. It waits on a pipe from the app:
// a byte means "woke normally"; the pipe closing without one means the app died, so undo the blackout.
func runGuard(_ ids: [CGDirectDisplayID]) -> Never {
    signal(SIGTERM, SIG_IGN)  // "killall NightOwl" must not take the guard down too
    if FileHandle.standardInput.readDataToEndOfFile().isEmpty {
        CGAssociateMouseAndMouseCursorPosition(1)
        restoreKeyboard()
        for id in ids {
            for _ in 1...5 where !onlineDisplays().contains(id) {
                _ = setDisplay(id, enabled: true)
                sleep(2)
            }
        }
    }
    exit(0)
}

// Borderless windows refuse key focus by default, and without focus no keys arrive.
final class BlackWindow: NSWindow {
    override var canBecomeKey: Bool { true }
}

final class AppDelegate: NSObject, NSApplicationDelegate, NSMenuDelegate {
    private let defaults = UserDefaults.standard
    private var statusItem: NSStatusItem!
    private var windows: [NSWindow] = []
    private var hotKey: EventHotKeyRef?
    private var assertions: [IOPMAssertionID] = []
    private var previousApp: NSRunningApplication?

    private var wakeCode: UInt32 { UInt32(defaults.integer(forKey: "wakeCode")) }
    private var wakeMods: UInt32 { UInt32(defaults.integer(forKey: "wakeMods")) }
    private var wakeLabel: String { defaults.string(forKey: "wakeLabel") ?? "Esc" }
    private var isBlack = false  // not derived from windows: macOS can briefly report zero screens
    private var disconnected: [CGDirectDisplayID] = []
    private var guardPipe: FileHandle?

    func applicationDidFinishLaunching(_ note: Notification) {
        restoreKeyboard()  // left dark if the Mac was powered off during a blackout
        defaults.register(defaults: ["wakeCode": kVK_Escape, "wakeMods": 0])
        statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.button?.image = NSImage(systemSymbolName: "moon.stars.fill", accessibilityDescription: "Night Owl")
        statusItem.menu = NSMenu()
        statusItem.menu?.delegate = self

        var spec = EventTypeSpec(eventClass: OSType(kEventClassKeyboard), eventKind: UInt32(kEventHotKeyPressed))
        InstallEventHandler(GetApplicationEventTarget(), { _, _, _ in
            (NSApp.delegate as? AppDelegate)?.wake()
            return noErr
        }, 1, &spec, nil, nil)

        // While black, swallow every key so a bumped keyboard can't type into hidden apps.
        NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [unowned self] e in
            guard isBlack else { return e }
            if UInt32(e.keyCode) == wakeCode && carbonModifiers(e.modifierFlags) == wakeMods { wake() }
            return nil
        }

        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
                                               object: nil, queue: .main) { [unowned self] _ in
            if isBlack { coverScreens() }
        }

        reportCrashIfAny()
        checkForUpdates(manual: false)
        Timer.scheduledTimer(withTimeInterval: 24 * 3600, repeats: true) { [unowned self] _ in checkForUpdates(manual: false) }

        // Test failsafe: black out now and restore on its own after N seconds.
        if let s = ProcessInfo.processInfo.environment["NIGHTOWL_TEST_SECONDS"], let seconds = Double(s) {
            blackOut()
            DispatchQueue.main.asyncAfter(deadline: .now() + seconds) { [unowned self] in
                wake()
                // Stay alive a while, so the test shows wake() brought the monitor back, not the exit.
                DispatchQueue.main.asyncAfter(deadline: .now() + 10) { NSApp.terminate(nil) }
            }
        }
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        menu.removeAllItems()
        menu.addItem(withTitle: "Black Out (wake: \(wakeLabel))", action: #selector(blackOut), keyEquivalent: "")
        menu.addItem(withTitle: "Set Wake Key…", action: #selector(chooseKey), keyEquivalent: "")
        menu.addItem(withTitle: "Check for Updates…", action: #selector(checkForUpdatesNow), keyEquivalent: "")
        menu.addItem(.separator())
        menu.addItem(withTitle: "Quit Night Owl", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "")
    }

    @objc func blackOut() {
        guard !isBlack else { return }
        // No wake key, no blackout: otherwise the screens could be stuck black.
        let id = EventHotKeyID(signature: OSType(0x4E4F574C), id: 1)
        let status = RegisterEventHotKey(wakeCode, wakeMods, id, GetApplicationEventTarget(), 0, &hotKey)
        guard status == noErr else {
            alert("Can’t use \(wakeLabel) as the wake key", "Another app may be using it. Choose a different key. (Error \(status))")
            return
        }
        // Keeping the display "awake" also stops the screen saver and lock from taking over the wake key.
        for type in [kIOPMAssertionTypePreventUserIdleSystemSleep, kIOPMAssertionTypePreventUserIdleDisplaySleep] {
            var assertion: IOPMAssertionID = 0
            if IOPMAssertionCreateWithName(type as CFString, IOPMAssertionLevel(kIOPMAssertionLevelOn),
                                           "Night Owl blackout" as CFString, &assertion) == kIOReturnSuccess {
                assertions.append(assertion)
            }
        }
        previousApp = NSWorkspace.shared.frontmostApplication
        isBlack = true
        coverScreens()
        // Only with the built-in screen on: macOS needs one display left. Otherwise the black cover does the job.
        let online = onlineDisplays()
        let builtinOn = online.contains { CGDisplayIsBuiltin($0) != 0 && CGDisplayIsActive($0) != 0 }
        let external = builtinOn ? online.filter { CGDisplayIsBuiltin($0) == 0 } : []
        let guarded = startGuard(external)
        darkenKeyboard()
        if guarded { disconnected = external.filter { setDisplay($0, enabled: false) } }
        CGDisplayHideCursor(CGMainDisplayID())
        // Freeze the cursor: black windows eat clicks, but hot corners fire on cursor position alone.
        CGAssociateMouseAndMouseCursorPosition(0)
    }

    // No guard, no disconnect: the monitor just stays covered in black.
    private func startGuard(_ ids: [CGDirectDisplayID]) -> Bool {
        let pipe = Pipe()
        let process = Process()
        process.executableURL = Bundle.main.executableURL
        process.arguments = ["--guard"] + ids.map(String.init)
        process.standardInput = pipe
        guard (try? process.run()) != nil else { return false }
        guardPipe = pipe.fileHandleForWriting
        return true
    }

    func applicationWillTerminate(_ note: Notification) { wake() }

    private func coverScreens() {
        windows.forEach { $0.orderOut(nil) }
        windows = NSScreen.screens.map { screen in
            let w = BlackWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            w.isReleasedWhenClosed = false
            w.backgroundColor = .black
            w.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
            w.collectionBehavior = [.canJoinAllSpaces, .fullScreenAuxiliary, .stationary]
            w.setFrame(screen.frame, display: true)
            w.orderFrontRegardless()
            return w
        }
        NSApp.activate(ignoringOtherApps: true)
        windows.first?.makeKey()
        // Park the cursor mid-screen, away from the hot corners.
        let main = CGDisplayBounds(CGMainDisplayID())
        CGWarpMouseCursorPosition(CGPoint(x: main.midX, y: main.midY))
    }

    func wake() {
        guard isBlack else { return }
        isBlack = false
        var allBack = true
        if !disconnected.isEmpty {
            for id in disconnected where !setDisplay(id, enabled: true) { allBack = false }
            disconnected = []
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { [unowned self] in
                if !isBlack && !onlineDisplays().contains(where: { CGDisplayIsBuiltin($0) == 0 }) {
                    alert("Your external monitor didn’t come back", "Unplug the monitor’s cable and plug it back in. If that doesn’t work, restart your Mac.")
                }
            }
        }
        // If a reconnect failed, send nothing: the guard then keeps retrying.
        if allBack { try? guardPipe?.write(contentsOf: Data([1])) }
        try? guardPipe?.close()
        guardPipe = nil
        windows.forEach { $0.orderOut(nil) }
        windows = []
        restoreKeyboard()  // after the covers go: a dozing Logitech keyboard can take a second or two
        if let hotKey { UnregisterEventHotKey(hotKey) }
        hotKey = nil
        assertions.forEach { IOPMAssertionRelease($0) }
        assertions = []
        CGAssociateMouseAndMouseCursorPosition(1)
        CGDisplayShowCursor(CGMainDisplayID())
        previousApp?.activate(options: [])
    }

    @objc private func chooseKey() {
        let a = NSAlert()
        a.messageText = "Press your wake key"
        a.informativeText = "Current: \(wakeLabel). Pick one you rarely press by accident."
        a.addButton(withTitle: "Cancel")
        let monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [unowned self] e in
            defaults.set(Int(e.keyCode), forKey: "wakeCode")
            defaults.set(Int(carbonModifiers(e.modifierFlags)), forKey: "wakeMods")
            defaults.set(keyLabel(e), forKey: "wakeLabel")
            NSApp.stopModal()
            a.window.orderOut(nil)
            return nil
        }
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
        if let monitor { NSEvent.removeMonitor(monitor) }
    }

    private var version: String { Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0" }

    @objc private func checkForUpdatesNow() { checkForUpdates(manual: true) }

    // Automatic checks tell you about each new version once; the menu item always answers.
    private func checkForUpdates(manual: Bool) {
        let url = URL(string: "https://api.github.com/repos/\(releasesRepo)/releases/latest")!
        URLSession.shared.dataTask(with: url) { data, _, _ in
            let json = data.flatMap { try? JSONSerialization.jsonObject(with: $0) as? [String: Any] }
            let tag = json?["tag_name"] as? String
            let page = (json?["html_url"] as? String).flatMap(URL.init)
            DispatchQueue.main.async { [unowned self] in
                guard !isBlack else { return }  // never pop up over a blackout
                guard let tag, let page else {
                    if manual { alert("Couldn’t check for updates", "Check your internet connection and try again.") }
                    return
                }
                guard isNewer(tag, than: version), manual || defaults.string(forKey: "notifiedVersion") != tag else {
                    if manual { alert("Night Owl is up to date", "You have version \(version).") }
                    return
                }
                defaults.set(tag, forKey: "notifiedVersion")
                let a = NSAlert()
                a.messageText = "Night Owl \(tag) is available"
                a.informativeText = "You have version \(version)."
                a.addButton(withTitle: "Download")
                a.addButton(withTitle: "Later")
                NSApp.activate(ignoringOtherApps: true)
                if a.runModal() == .alertFirstButtonReturn { NSWorkspace.shared.open(page) }
            }
        }.resume()
    }

    // macOS writes crash reports itself; this offers to email the newest one after a crash.
    private func reportCrashIfAny() {
        let lastCheck = defaults.object(forKey: "lastCrashCheck") as? Date
        defaults.set(Date(), forKey: "lastCrashCheck")
        guard let lastCheck else { return }  // first launch: don't dig up old crashes
        let dir = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/DiagnosticReports")
        let files = (try? FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])) ?? []
        let date = { (u: URL) in (try? u.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast }
        guard let report = files.filter({ $0.lastPathComponent.hasPrefix("NightOwl") && date($0) > lastCheck })
                                .max(by: { date($0) < date($1) }) else { return }
        let a = NSAlert()
        a.messageText = "Night Owl quit unexpectedly"
        a.informativeText = "Send the crash report to the developer? You’ll see the email before it goes."
        a.addButton(withTitle: "Send Report…")
        a.addButton(withTitle: "Don’t Send")
        NSApp.activate(ignoringOtherApps: true)
        guard a.runModal() == .alertFirstButtonReturn else { return }
        let subject = "Night Owl \(version) crash report"
        if let mail = NSSharingService(named: .composeEmail), mail.canPerform(withItems: [report]) {
            mail.recipients = [crashEmail]
            mail.subject = subject
            mail.perform(withItems: [report])
        } else {
            // No Mail account: open a blank email and show the file to attach by hand.
            NSWorkspace.shared.activateFileViewerSelecting([report])
            var c = URLComponents(string: "mailto:\(crashEmail)")!
            c.queryItems = [URLQueryItem(name: "subject", value: subject)]
            if let url = c.url { NSWorkspace.shared.open(url) }
        }
    }

    private func alert(_ title: String, _ text: String) {
        let a = NSAlert()
        a.messageText = title
        a.informativeText = text
        NSApp.activate(ignoringOtherApps: true)
        a.runModal()
    }
}

if CommandLine.arguments.contains("--selfcheck") {
    precondition(carbonModifiers([]) == 0)
    precondition(carbonModifiers([.command, .shift]) == UInt32(cmdKey | shiftKey))
    precondition(carbonModifiers([.function, .capsLock]) == 0, "F-keys and caps lock must not change the match")
    precondition(NSClassFromString("KeyboardBrightnessClient") == nil || keyboard != nil, "macOS changed the keyboard backlight calls")
    let config: [UInt8] = [1, 25, 61, 1, 0, 7, 60, 0, 60, 0, 60, 0]  // read from an MX Keys Mini
    precondition(logiBacklightWrite(config, on: false, level: 7) == [0, 25, 0xFF, 7, 60, 0, 60, 0, 60, 0])
    precondition(isNewer("v0.10", than: "0.9") && isNewer("0.2", than: "0.1"))
    precondition(!isNewer("v0.1", than: "0.1") && !isNewer("0.1", than: "0.2"))
    print("selfcheck ok")
    exit(0)
}

if CommandLine.arguments.dropFirst().first == "--guard" {
    runGuard(CommandLine.arguments.dropFirst(2).compactMap { CGDirectDisplayID($0) })
}
signal(SIGPIPE, SIG_IGN)  // writing to a guard that has died must not kill the app

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
