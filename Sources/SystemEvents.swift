// Kleine Systemereignisse für die Notch-Anzeige: Lautstärke, Helligkeit,
// Strom an/ab, Akku voll, Akku niedrig, Stromsparmodus.
//
// Lautstärke- und Helligkeitstasten fängt Tresen selbst ab (Event Tap, braucht
// Bedienungshilfen) und stellt den Wert selbst ein. Sonst zeigt macOS 27
// zusätzlich sein eigenes Banner oben rechts. Mit ⌥ (ohne ⇧) gehen die Tasten
// wie gewohnt an macOS (öffnet die Einstellungen), ⌥⇧ macht feine Schritte.

import AppKit
import AudioToolbox
import CoreAudio
import IOKit.ps

enum NotchEventKind: String, CaseIterable {
    case volume, brightness, power, charged, lowBattery, lowPowerMode

    var defaultsKey: String { "notch.\(rawValue)" }

    var title: String {
        switch self {
        case .volume: tr("Lautstärke", "Volume")
        case .brightness: tr("Helligkeit", "Brightness")
        case .power: tr("Strom angeschlossen / getrennt", "Power Connected / Disconnected")
        case .charged: tr("Akku voll", "Battery Full")
        case .lowBattery: tr("Akku niedrig (20 % und 10 %)", "Battery Low (20% and 10%)")
        case .lowPowerMode: tr("Stromsparmodus an / aus", "Low Power Mode On / Off")
        }
    }
}

final class SystemEvents {
    var show: (NotchContent) -> Void = { _ in }
    var isEnabled: (NotchEventKind) -> Bool = { _ in true }

    private var tap: CFMachPort?
    private var tapSource: CFRunLoopSource?
    private var lastPower: PowerState?
    private var chargedShown = false
    private var lastLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    private var brightnessTarget: Float?
    private var brightnessTimer: Timer?
    private var keys = Rules.KeyFollow()

    /// Bedienungshilfen erlaubt (für die aktuelle Signatur).
    var hasKeyAccess: Bool { AXIsProcessTrusted() }

    /// Erlaubt und gewünscht, aber macOS hat den Event Tap nicht angelegt (wird alle 2 s neu versucht).
    var keysUnavailable: Bool { tap == nil && (isEnabled(.volume) || isEnabled(.brightness)) && AXIsProcessTrusted() }

    func start() {
        lastPower = PowerState.read()
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            Unmanaged<SystemEvents>.fromOpaque(context).takeUnretainedValue().powerChanged(to: PowerState.read())
        }, context)?.takeRetainedValue() {
            // Auch während ein Tresen-Menü oder -Dialog offen ist.
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        }
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil,
                                               queue: .main) { [weak self] _ in self?.lowPowerChanged() }
        updateTap()
        // macOS meldet nicht, wenn die Bedienungshilfen erteilt oder entzogen werden (auch nicht,
        // wenn sie nach einem Update nicht mehr gelten), also regelmäßig nachsehen.
        let timer = Timer(timeInterval: 2, repeats: true) { [weak self] _ in self?.updateTap() }
        timer.tolerance = 0.5
        RunLoop.main.add(timer, forMode: .common)
    }

    /// Systemdialog für die Bedienungshilfen zeigen.
    func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        updateTap()
    }

    /// Tap nur halten, solange er gebraucht wird und erlaubt ist. Sonst liefe jedes
    /// systemdefinierte Ereignis (auch Mausklicks) umsonst durch Tresen.
    func updateTap() {
        let wanted = isEnabled(.volume) || isEnabled(.brightness)
        let trusted = AXIsProcessTrusted()
        if let tap {
            if !wanted || !trusted {
                removeTap()
            } else if !CGEvent.tapIsEnabled(tap: tap) {
                CGEvent.tapEnable(tap: tap, enable: true)
            }
        } else if wanted && trusted {
            installTap()
        }
    }

    private func installTap() {
        let mask = CGEventMask(1 << 14) // NX_SYSDEFINED: Medientasten
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: tapCallback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        tapSource = source
    }

    private func removeTap() {
        guard let tap else { return }
        CGEvent.tapEnable(tap: tap, enable: false)
        if let tapSource { CFRunLoopRemoveSource(CFRunLoopGetMain(), tapSource, .commonModes) }
        CFMachPortInvalidate(tap)
        self.tap = nil
        tapSource = nil
    }

    // MARK: Tasten

    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass
        }
        guard type.rawValue == 14, let ns = NSEvent(cgEvent: event), ns.subtype.rawValue == 8 else { return pass }
        switch Self.route(data1: ns.data1, flags: ns.modifierFlags, keys: &keys) {
        case .pass:
            return pass
        case .swallow:
            return nil
        case .volume(let key, let fine, let shift):
            var taken = false
            // Geräte ohne regelbare Lautstärke (oder ohne Stummschalter) bleiben bei macOS,
            // ebenso wenn der Stand gerade nicht lesbar ist.
            if isEnabled(.volume), let device = Audio.outputDevice(), Audio.canSetVolume(device),
               key != 7 || Audio.canMute(device) {
                taken = changeVolume(device, key: key, fine: fine, shift: shift)
            }
            keys.pressed(key, taken: taken)
            return taken ? nil : pass
        case .brightness(let up, let fine):
            var taken = false
            // Nur den eingebauten Bildschirm, und nur wenn der Zeiger auf ihm ist: Externe
            // Apple-Monitore regelt dann weiter macOS.
            if isEnabled(.brightness), let display = Brightness.builtinDisplay(),
               Brightness.pointerDisplay().map({ $0 == display }) ?? true, Brightness.get(display) != nil {
                changeBrightness(display, up: up, fine: fine)
                taken = true
            }
            keys.pressed(up ? 2 : 3, taken: taken)
            return taken ? nil : pass
        }
    }

    /// Weg eines Medientasten-Ereignisses: Tresen soll etwas ändern, das Ereignis gehört zu einem
    /// übernommenen Drücken (schlucken), oder es geht an macOS.
    enum Route: Equatable {
        case pass, swallow
        case volume(key: Int, fine: Bool, shift: Bool)
        case brightness(up: Bool, fine: Bool)
    }

    /// Wiederholungen und Loslassen folgen immer dem Drücken, auch wenn ⌥ inzwischen anders steht:
    /// Nur nach einem von Tresen übernommenen Drücken ändert eine Wiederholung etwas, sonst geht
    /// sie an macOS. Ein Drücken mit ⌥ geht an macOS und wird so vermerkt.
    static func route(data1: Int, flags: NSEvent.ModifierFlags, keys: inout Rules.KeyFollow) -> Route {
        let key = (data1 & 0xFFFF_0000) >> 16
        guard [0, 1, 2, 3, 7].contains(key) else { return .pass }
        let released = ((data1 & 0xFF00) >> 8) != 0xA
        let repeating = data1 & 0x1 != 0
        let media = mediaKey(data1: data1, flags: flags)
        if released || repeating {
            guard keys.follow(key, released: released) else { return .pass }
            switch media {
            case .volume(let key, true, let fine, let shift):
                return .volume(key: key, fine: fine, shift: shift)
            case .brightness(let up, true, let fine):
                return .brightness(up: up, fine: fine)
            default:
                return .swallow
            }
        }
        switch media {
        case .volume(let key, true, let fine, let shift):
            return .volume(key: key, fine: fine, shift: shift)
        case .brightness(let up, true, let fine):
            return .brightness(up: up, fine: fine)
        default:
            keys.pressed(key, taken: false)
            return .pass
        }
    }

    /// Was eine Medientaste auslöst, nur aus `data1` des Ereignisses und den Sondertasten.
    enum MediaKey: Equatable {
        /// An macOS weitergeben: ⌥ allein (öffnet die Einstellungen) und alle anderen Medientasten.
        case toMacOS
        /// `act`: jetzt ändern. Nicht beim Loslassen und nicht bei gehaltener Stummtaste.
        case volume(key: Int, act: Bool, fine: Bool, shift: Bool)
        case brightness(up: Bool, act: Bool, fine: Bool)
    }

    static func mediaKey(data1: Int, flags: NSEvent.ModifierFlags) -> MediaKey {
        let key = (data1 & 0xFFFF_0000) >> 16
        let isDown = ((data1 & 0xFF00) >> 8) == 0xA
        let isRepeat = data1 & 0x1 != 0
        if flags.contains(.option) && !flags.contains(.shift) { return .toMacOS }
        let fine = flags.contains(.option) && flags.contains(.shift)
        switch key {
        case 0, 1, 7: // lauter, leiser, stumm
            // Stumm nicht per Tastenwiederholung hin- und herschalten.
            return .volume(key: key, act: isDown && !(key == 7 && isRepeat), fine: fine, shift: flags.contains(.shift))
        case 2, 3: // heller, dunkler
            return .brightness(up: key == 2, act: isDown, fine: fine)
        default:
            return .toMacOS
        }
    }

    /// Gibt false zurück, wenn der Stand nicht lesbar ist (etwa weil das Gerät gerade wechselt).
    /// Dann übernimmt macOS die Taste.
    private func changeVolume(_ device: AudioObjectID, key: Int, fine: Bool, shift: Bool) -> Bool {
        guard var volume = Audio.volume(device) else { return false }
        var muted = Audio.isMuted(device)
        let before = (volume, muted)
        var applied = true
        switch key {
        case 7:
            muted.toggle()
            applied = Audio.setMuted(device, muted)
        case 0:
            if muted { muted = false; applied = Audio.setMuted(device, false) }
            volume = Self.nextLevel(volume, up: true, fine: fine)
            applied = Audio.setVolume(device, volume) && applied
        default:
            volume = Self.nextLevel(volume, up: false, fine: fine)
            applied = Audio.setVolume(device, volume)
        }
        if !applied {
            // Das Gerät hat abgelehnt (z. B. exklusiv von einer anderen App belegt): echten Stand zeigen.
            volume = Audio.volume(device) ?? before.0
            muted = Audio.isMuted(device)
        }
        show(Self.volumeContent(Double(volume), muted: muted, previous: Double(before.0), wasMuted: before.1))
        // Wie macOS: Klick bei „Feedback bei Lautstärkeänderung“, ⇧ kehrt es für diesen Druck um.
        if applied, key != 7, !muted, Self.playsFeedback != (shift && !fine) {
            Self.feedbackSound?.stop()
            Self.feedbackSound?.play()
        }
        return true
    }

    private static let feedbackSound = NSSound(
        contentsOfFile: "/System/Library/LoginPlugins/BezelServices.loginPlugin/Contents/Resources/volume.aiff",
        byReference: true)

    private static var playsFeedback: Bool {
        (CFPreferencesCopyAppValue("com.apple.sound.beep.feedback" as CFString, kCFPreferencesAnyApplication)
            as? Int ?? 0) == 1
    }

    private func changeBrightness(_ display: CGDirectDisplayID, up: Bool, fine: Bool) {
        guard let now = Brightness.get(display) else { return }
        let base = brightnessTarget ?? now
        let target = Self.nextLevel(base, up: up, fine: fine)
        brightnessTarget = target
        show(Self.brightnessContent(Double(target), previous: Double(base)))

        // Sanft überblenden wie macOS, in ~0,12 s. Auch während ein Tresen-Dialog offen ist.
        brightnessTimer?.invalidate()
        let start = now
        var frame = 0
        let timer = Timer(timeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            frame += 1
            let t = min(1, Float(frame) / 7)
            Brightness.set(display, start + (target - start) * t)
            if t >= 1 {
                timer.invalidate()
                self?.brightnessTimer = nil
                self?.brightnessTarget = nil
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        brightnessTimer = timer
    }

    /// Nächster Stand in Sechzehntel- (fein: Vierundsechzigstel-)Schritten wie macOS,
    /// krumme Werte rasten dabei ein.
    static func nextLevel(_ value: Float, up: Bool, fine: Bool) -> Float {
        let steps: Float = fine ? 64 : 16
        // Ungültige Werte wie 0 behandeln: min(1, NaN) ergäbe sonst 100 %.
        let current = value.isFinite ? max(0, min(1, value)) : 0
        return max(0, min(1, ((current * steps).rounded() + (up ? 1 : -1)) / steps))
    }

    // MARK: Strom und Akku

    /// Welche Anzeigen ein Wechsel des Akkuzustands auslöst (vor den Schaltern im Menü).
    static func powerEvents(from old: PowerState, to new: PowerState, chargedShown: Bool) -> [NotchEventKind] {
        var kinds: [NotchEventKind] = []
        if new.onAC != old.onAC {
            kinds.append(.power)
        } else if new.onAC, new.charged, !old.charged, !chargedShown {
            // Einmal pro Einstecken: Mit Ladegrenze kann „geladen“ mehrmals kippen.
            kinds.append(.charged)
        }
        if !new.onAC, [20, 10].contains(where: { old.percent > $0 && new.percent <= $0 }) {
            kinds.append(.lowBattery)
        }
        return kinds
    }

    /// Neuer Akkustand: aus IOKit, in den Prüfungen von Hand.
    func powerChanged(to new: PowerState?) {
        guard let new else { return }
        guard let old = lastPower else { lastPower = new; return }
        lastPower = new
        if new.onAC != old.onAC { chargedShown = false }
        for kind in Self.powerEvents(from: old, to: new, chargedShown: chargedShown) where isEnabled(kind) {
            switch kind {
            case .power: show(Self.powerContent(new))
            case .charged:
                chargedShown = true
                show(Self.chargedContent())
            case .lowBattery: show(Self.lowBatteryContent(new.percent))
            default: break
            }
        }
    }

    private func lowPowerChanged() {
        let on = ProcessInfo.processInfo.isLowPowerModeEnabled
        guard on != lastLowPower else { return }
        lastLowPower = on
        if isEnabled(.lowPowerMode) { show(Self.lowPowerContent(on)) }
    }

    // MARK: Inhalte

    /// Symbol folgt dem gleitenden Balken, damit die Wellen mit ihm kommen und gehen.
    static func volumeContent(_ level: Double, muted: Bool, previous: Double? = nil,
                              wasMuted: Bool? = nil) -> NotchContent {
        let symbol: (Double) -> String = { value in
            muted ? "speaker.slash.fill"
                : value <= 0.001 ? "speaker.fill"
                : value < 0.34 ? "speaker.wave.1.fill"
                : value < 0.67 ? "speaker.wave.2.fill" : "speaker.wave.3.fill"
        }
        return NotchContent(kind: "volume", symbol: symbol(level), trailing: .bar(level, dimmed: muted),
                            duration: 1.5, previous: previous, wasDimmed: wasMuted, symbolForLevel: symbol)
    }

    static func brightnessContent(_ level: Double, previous: Double? = nil) -> NotchContent {
        let symbol: (Double) -> String = { $0 < 0.5 ? "sun.min.fill" : "sun.max.fill" }
        return NotchContent(kind: "brightness", symbol: symbol(level), trailing: .bar(level, dimmed: false),
                            duration: 1.5, previous: previous, symbolForLevel: symbol)
    }

    static func powerContent(_ state: PowerState) -> NotchContent {
        if state.onAC {
            return NotchContent(kind: "power", symbol: "bolt.fill", tint: .systemGreen,
                                trailing: .text(Text.percent(state.percent)), trailingTint: .systemGreen, duration: 2.5)
        }
        return NotchContent(kind: "power", symbol: batterySymbol(state.percent),
                            trailing: .text(Text.percent(state.percent)), duration: 2.5)
    }

    static func chargedContent() -> NotchContent {
        NotchContent(kind: "charged", symbol: "battery.100percent", tint: .systemGreen,
                     trailing: .text(tr("Geladen", "Charged")), trailingTint: .systemGreen, duration: 2.5)
    }

    static func lowBatteryContent(_ percent: Int) -> NotchContent {
        NotchContent(kind: "lowBattery", symbol: batterySymbol(percent), tint: .systemRed,
                     trailing: .text(Text.percent(percent)), trailingTint: .systemRed, duration: 3)
    }

    static func lowPowerContent(_ on: Bool) -> NotchContent {
        NotchContent(kind: "lowPowerMode", symbol: "battery.75percent", tint: on ? .systemYellow : .white,
                     trailing: .text(on ? tr("Stromsparen an", "Low Power On") : tr("Stromsparen aus", "Low Power Off")),
                     trailingTint: on ? .systemYellow : .white, duration: 2.5)
    }

    private static func batterySymbol(_ percent: Int) -> String {
        switch percent {
        case ..<13: "battery.0percent"
        case ..<38: "battery.25percent"
        case ..<63: "battery.50percent"
        case ..<88: "battery.75percent"
        default: "battery.100percent"
        }
    }

    /// Alle Anzeigen nacheinander, zum Ausprobieren.
    func demo() {
        let percent = lastPower?.percent ?? 80
        show(Self.volumeContent(0.6, muted: false, previous: 0.3, wasMuted: false))
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { self.show(Self.volumeContent(0.69, muted: false)) }
        for content in [Self.powerContent(PowerState(onAC: true, percent: percent, charged: false)),
                        Self.lowPowerContent(true), Self.lowBatteryContent(10), Self.chargedContent()] {
            show(content)
        }
    }
}

private func tapCallback(proxy: CGEventTapProxy, type: CGEventType, event: CGEvent,
                         refcon: UnsafeMutableRawPointer?) -> Unmanaged<CGEvent>? {
    guard let refcon else { return Unmanaged.passUnretained(event) }
    return Unmanaged<SystemEvents>.fromOpaque(refcon).takeUnretainedValue().handle(type, event)
}

// MARK: - Ton (CoreAudio)

enum Audio {
    static func outputDevice() -> AudioObjectID? {
        var address = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyDefaultOutputDevice,
                                                 mScope: kAudioObjectPropertyScopeGlobal,
                                                 mElement: kAudioObjectPropertyElementMain)
        var device = AudioObjectID(0)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let status = AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &device)
        return status == noErr && device != 0 ? device : nil
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioDevicePropertyScopeOutput,
                                   mElement: kAudioObjectPropertyElementMain)
    }

    static func canSetVolume(_ device: AudioObjectID) -> Bool {
        var addr = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        var settable: DarwinBoolean = false
        return AudioObjectHasProperty(device, &addr)
            && AudioObjectIsPropertySettable(device, &addr, &settable) == noErr && settable.boolValue
    }

    static func volume(_ device: AudioObjectID) -> Float? {
        var addr = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        var value: Float32 = 0
        var size = UInt32(MemoryLayout<Float32>.size)
        // Manche Treiber liefern Unsinn (NaN, unendlich): dann gilt der Stand als nicht lesbar.
        guard AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &value) == noErr, value.isFinite else { return nil }
        return max(0, min(1, value))
    }

    @discardableResult
    static func setVolume(_ device: AudioObjectID, _ value: Float) -> Bool {
        var addr = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        var v = Float32(value)
        return AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &v) == noErr
    }

    static func canMute(_ device: AudioObjectID) -> Bool {
        var addr = address(kAudioDevicePropertyMute)
        var settable: DarwinBoolean = false
        return AudioObjectHasProperty(device, &addr)
            && AudioObjectIsPropertySettable(device, &addr, &settable) == noErr && settable.boolValue
    }

    static func isMuted(_ device: AudioObjectID) -> Bool {
        var addr = address(kAudioDevicePropertyMute)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &value) == noErr && value != 0
    }

    @discardableResult
    static func setMuted(_ device: AudioObjectID, _ muted: Bool) -> Bool {
        var addr = address(kAudioDevicePropertyMute)
        guard AudioObjectHasProperty(device, &addr) else { return false }
        var value: UInt32 = muted ? 1 : 0
        return AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value) == noErr
    }
}

// MARK: - Helligkeit (DisplayServices, privat, nur eingebauter Bildschirm)

enum Brightness {
    private typealias GetFn = @convention(c) (CGDirectDisplayID, UnsafeMutablePointer<Float>) -> Int32
    private typealias SetFn = @convention(c) (CGDirectDisplayID, Float) -> Int32
    private typealias CanFn = @convention(c) (CGDirectDisplayID) -> Bool

    private static let handle = dlopen("/System/Library/PrivateFrameworks/DisplayServices.framework/DisplayServices", RTLD_NOW)
    private static let getFn = dlsym(handle, "DisplayServicesGetBrightness").map { unsafeBitCast($0, to: GetFn.self) }
    private static let setFn = dlsym(handle, "DisplayServicesSetBrightness").map { unsafeBitCast($0, to: SetFn.self) }
    private static let canFn = dlsym(handle, "DisplayServicesCanChangeBrightness").map { unsafeBitCast($0, to: CanFn.self) }

    static func builtinDisplay() -> CGDirectDisplayID? {
        guard getFn != nil, setFn != nil else { return nil }
        var ids = [CGDirectDisplayID](repeating: 0, count: 16)
        var count: UInt32 = 0
        guard CGGetActiveDisplayList(16, &ids, &count) == .success else { return nil }
        return ids.prefix(Int(count)).first { CGDisplayIsBuiltin($0) != 0 && (canFn?($0) ?? true) }
    }

    /// Bildschirm unter dem Mauszeiger.
    static func pointerDisplay() -> CGDirectDisplayID? {
        guard let point = CGEvent(source: nil)?.location else { return nil }
        var id: CGDirectDisplayID = 0
        var count: UInt32 = 0
        guard CGGetDisplaysWithPoint(point, 1, &id, &count) == .success, count > 0 else { return nil }
        return id
    }

    static func get(_ display: CGDirectDisplayID) -> Float? {
        var value: Float = 0
        guard getFn?(display, &value) == 0, value.isFinite else { return nil }
        return max(0, min(1, value))
    }

    static func set(_ display: CGDirectDisplayID, _ value: Float) {
        _ = setFn?(display, max(0, min(1, value)))
    }
}

// MARK: - Startzeit von Prozessen

enum Processes {
    /// Startzeit laut Kernel. Anders als `launchDate` gibt es sie auch für Kopien, die nicht über
    /// LaunchServices gestartet wurden (etwa direkt aus dem Terminal). nil, wenn es den Prozess nicht gibt.
    static func started(pid: pid_t) -> Date? {
        var info = kinfo_proc(), size = MemoryLayout<kinfo_proc>.stride
        var mib: [Int32] = [CTL_KERN, KERN_PROC, KERN_PROC_PID, pid]
        guard pid > 0, sysctl(&mib, 4, &info, &size, nil, 0) == 0, size > 0 else { return nil }
        let start = info.kp_proc.p_un.__p_starttime
        return Date(timeIntervalSince1970: TimeInterval(start.tv_sec) + TimeInterval(start.tv_usec) / 1_000_000)
    }
}

// MARK: - Akku (IOKit)

struct PowerState {
    var onAC: Bool
    var percent: Int
    var charged: Bool

    static func read() -> PowerState? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let list = IOPSCopyPowerSourcesList(info)?.takeRetainedValue() as? [CFTypeRef] else { return nil }
        for source in list {
            guard let d = IOPSGetPowerSourceDescription(info, source)?.takeUnretainedValue() as? [String: Any],
                  (d[kIOPSTypeKey] as? String) == kIOPSInternalBatteryType else { continue }
            let current = d[kIOPSCurrentCapacityKey] as? Int ?? 0
            let max = max(d[kIOPSMaxCapacityKey] as? Int ?? 100, 1)
            return PowerState(onAC: (d[kIOPSPowerSourceStateKey] as? String) == kIOPSACPowerValue,
                              percent: Int((Double(current) / Double(max) * 100).rounded()),
                              charged: d[kIOPSIsChargedKey] as? Bool ?? false)
        }
        return nil
    }
}
