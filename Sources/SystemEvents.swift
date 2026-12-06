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
        case .power: tr("Strom angeschlossen / getrennt", "Power connected / disconnected")
        case .charged: tr("Akku voll", "Battery full")
        case .lowBattery: tr("Akku niedrig (20 % und 10 %)", "Battery low (20% and 10%)")
        case .lowPowerMode: tr("Stromsparmodus an / aus", "Low Power Mode on / off")
        }
    }

    /// Braucht den Event Tap und damit die Bedienungshilfen-Erlaubnis.
    var needsAccessibility: Bool { self == .volume || self == .brightness }
}

final class SystemEvents {
    var show: (NotchContent) -> Void = { _ in }
    var isEnabled: (NotchEventKind) -> Bool = { _ in true }

    private var tap: CFMachPort?
    private var trustTimer: Timer?
    private var lastPower: PowerState?
    private var lastLowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
    private var brightnessTarget: Float?
    private var brightnessTimer: Timer?

    var hasKeyAccess: Bool { tap != nil }

    func start() {
        lastPower = PowerState.read()
        let context = Unmanaged.passUnretained(self).toOpaque()
        if let source = IOPSNotificationCreateRunLoopSource({ context in
            guard let context else { return }
            Unmanaged<SystemEvents>.fromOpaque(context).takeUnretainedValue().powerChanged()
        }, context)?.takeRetainedValue() {
            CFRunLoopAddSource(CFRunLoopGetMain(), source, .defaultMode)
        }
        NotificationCenter.default.addObserver(forName: .NSProcessInfoPowerStateDidChange, object: nil,
                                               queue: .main) { [weak self] _ in self?.lowPowerChanged() }
        installTapWhenAllowed()
    }

    /// Systemdialog für die Bedienungshilfen zeigen.
    func requestAccessibility() {
        let options = [kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String: true] as CFDictionary
        _ = AXIsProcessTrustedWithOptions(options)
        installTapWhenAllowed()
    }

    /// Den Tap anlegen, sobald die Erlaubnis da ist (macOS meldet sie nicht, also nachsehen).
    func installTapWhenAllowed() {
        guard tap == nil else { return }
        if installTap() { return }
        guard trustTimer == nil else { return }
        trustTimer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] timer in
            guard let self else { timer.invalidate(); return }
            if self.installTap() {
                timer.invalidate()
                self.trustTimer = nil
            }
        }
    }

    private func installTap() -> Bool {
        guard tap == nil else { return true }
        guard AXIsProcessTrusted() else { return false }
        let mask = CGEventMask(1 << 14) // NX_SYSDEFINED: Medientasten
        guard let tap = CGEvent.tapCreate(tap: .cgSessionEventTap, place: .headInsertEventTap, options: .defaultTap,
                                          eventsOfInterest: mask, callback: tapCallback,
                                          userInfo: Unmanaged.passUnretained(self).toOpaque()) else { return false }
        let source = CFMachPortCreateRunLoopSource(nil, tap, 0)
        CFRunLoopAddSource(CFRunLoopGetMain(), source, .commonModes)
        CGEvent.tapEnable(tap: tap, enable: true)
        self.tap = tap
        return true
    }

    // MARK: Tasten

    fileprivate func handle(_ type: CGEventType, _ event: CGEvent) -> Unmanaged<CGEvent>? {
        let pass = Unmanaged.passUnretained(event)
        if type == .tapDisabledByTimeout || type == .tapDisabledByUserInput {
            if let tap { CGEvent.tapEnable(tap: tap, enable: true) }
            return pass
        }
        guard type.rawValue == 14, let ns = NSEvent(cgEvent: event), ns.subtype.rawValue == 8 else { return pass }
        let key = (ns.data1 & 0xFFFF_0000) >> 16
        let isDown = ((ns.data1 & 0xFF00) >> 8) == 0xA
        let flags = ns.modifierFlags
        if flags.contains(.option) && !flags.contains(.shift) { return pass }
        let fine = flags.contains(.option) && flags.contains(.shift)

        switch key {
        case 0, 1, 7: // lauter, leiser, stumm
            guard isEnabled(.volume), let device = Audio.outputDevice(), Audio.canSetVolume(device) else { return pass }
            if isDown { changeVolume(device, key: key, fine: fine) }
            return nil
        case 2, 3: // heller, dunkler
            guard isEnabled(.brightness), let display = Brightness.builtinDisplay() else { return pass }
            if isDown { changeBrightness(display, up: key == 2, fine: fine) }
            return nil
        default:
            return pass
        }
    }

    private func changeVolume(_ device: AudioObjectID, key: Int, fine: Bool) {
        let steps: Float = fine ? 64 : 16
        var volume = Audio.volume(device) ?? 0
        var muted = Audio.isMuted(device)
        let before = (volume, muted)
        switch key {
        case 7:
            muted.toggle()
            Audio.setMuted(device, muted)
        case 0:
            if muted { muted = false; Audio.setMuted(device, false) }
            volume = min(1, ((volume * steps).rounded() + 1) / steps)
            Audio.setVolume(device, volume)
        default:
            volume = max(0, ((volume * steps).rounded() - 1) / steps)
            Audio.setVolume(device, volume)
        }
        show(Self.volumeContent(Double(volume), muted: muted, previous: Double(before.0), wasMuted: before.1))
    }

    private func changeBrightness(_ display: CGDirectDisplayID, up: Bool, fine: Bool) {
        guard let now = Brightness.get(display) else { return }
        let steps: Float = fine ? 64 : 16
        let base = brightnessTarget ?? now
        let target = max(0, min(1, ((base * steps).rounded() + (up ? 1 : -1)) / steps))
        brightnessTarget = target
        show(Self.brightnessContent(Double(target), previous: Double(base)))

        // Sanft überblenden wie macOS, in ~0,12 s.
        brightnessTimer?.invalidate()
        let start = now
        var frame = 0
        brightnessTimer = Timer.scheduledTimer(withTimeInterval: 1.0 / 60, repeats: true) { [weak self] timer in
            frame += 1
            let t = min(1, Float(frame) / 7)
            Brightness.set(display, start + (target - start) * t)
            if t >= 1 {
                timer.invalidate()
                self?.brightnessTimer = nil
                self?.brightnessTarget = nil
            }
        }
    }

    // MARK: Strom und Akku

    private func powerChanged() {
        guard let new = PowerState.read() else { return }
        guard let old = lastPower else { lastPower = new; return }
        lastPower = new
        if new.onAC != old.onAC {
            if isEnabled(.power) { show(Self.powerContent(new)) }
        } else if new.onAC, new.charged, !old.charged, isEnabled(.charged) {
            show(Self.chargedContent())
        }
        if !new.onAC, isEnabled(.lowBattery), [20, 10].contains(where: { old.percent > $0 && new.percent <= $0 }) {
            show(Self.lowBatteryContent(new.percent))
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
        for content in [Self.powerContent(PowerState(onAC: true, percent: percent, charging: true, charged: false)),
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
        return AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &value) == noErr ? value : nil
    }

    static func setVolume(_ device: AudioObjectID, _ value: Float) {
        var addr = address(kAudioHardwareServiceDeviceProperty_VirtualMainVolume)
        var v = Float32(value)
        AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<Float32>.size), &v)
    }

    static func isMuted(_ device: AudioObjectID) -> Bool {
        var addr = address(kAudioDevicePropertyMute)
        var value: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(device, &addr, 0, nil, &size, &value) == noErr && value != 0
    }

    static func setMuted(_ device: AudioObjectID, _ muted: Bool) {
        var addr = address(kAudioDevicePropertyMute)
        guard AudioObjectHasProperty(device, &addr) else { return }
        var value: UInt32 = muted ? 1 : 0
        AudioObjectSetPropertyData(device, &addr, 0, nil, UInt32(MemoryLayout<UInt32>.size), &value)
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

    static func get(_ display: CGDirectDisplayID) -> Float? {
        var value: Float = 0
        return getFn?(display, &value) == 0 ? value : nil
    }

    static func set(_ display: CGDirectDisplayID, _ value: Float) {
        _ = setFn?(display, max(0, min(1, value)))
    }
}

// MARK: - Akku (IOKit)

struct PowerState: Equatable {
    var onAC: Bool
    var percent: Int
    var charging: Bool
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
                              charging: d[kIOPSIsChargingKey] as? Bool ?? false,
                              charged: d[kIOPSIsChargedKey] as? Bool ?? false)
        }
        return nil
    }
}
