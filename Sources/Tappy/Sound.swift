import AppKit
import CoreAudio

/// Asks macOS whether an app is producing sound right now. An app's own Play
/// button can be out of date while its window is covered.
enum Sound {
    static func comes(from app: NSRunningApplication) -> Bool {
        guard let bundle = app.bundleIdentifier else { return false }
        return processes().contains { process in
            guard number(process, kAudioProcessPropertyIsRunningOutput) == 1 else { return false }
            let id = name(process)
            return id == bundle || id.hasPrefix(bundle + ".")
        }
    }
    /// Waits for the sound to start or end. An app keeps the speaker for a
    /// moment after a pause.
    static func becomes(_ on: Bool, from app: NSRunningApplication, within seconds: Double) async -> Bool {
        for _ in 0..<Int(seconds * 5) { if comes(from: app) == on { return true }; await Hands.pause(200) }
        return comes(from: app) == on
    }

    private static func address(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    }
    private static func processes() -> [AudioObjectID] {
        var place = address(kAudioHardwarePropertyProcessObjectList), size: UInt32 = 0
        let system = AudioObjectID(kAudioObjectSystemObject)
        guard AudioObjectGetPropertyDataSize(system, &place, 0, nil, &size) == noErr, size > 0 else { return [] }
        var list = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        return AudioObjectGetPropertyData(system, &place, 0, nil, &size, &list) == noErr ? list : []
    }
    private static func number(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) -> UInt32 {
        var place = address(selector), value: UInt32 = 0, size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(object, &place, 0, nil, &size, &value) == noErr ? value : 0
    }
    private static func name(_ object: AudioObjectID) -> String {
        var place = address(kAudioProcessPropertyBundleID), value: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(object, &place, 0, nil, &size, &value) == noErr else { return "" }
        return (value?.takeRetainedValue() as String?) ?? ""
    }
}
