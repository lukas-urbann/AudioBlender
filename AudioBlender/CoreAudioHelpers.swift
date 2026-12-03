import CoreAudio
import Foundation

/// Chyba z Core Audio. Core Audio vrací číselné kódy (OSStatus), často jsou to
/// čtyři ASCII znaky (např. 'who?'), proto je zkusíme převést na čitelný text.
struct CoreAudioError: LocalizedError {
    let status: OSStatus
    let operation: String

    var errorDescription: String? {
        "\(operation) selhalo (OSStatus \(status) \(fourCC))"
    }

    private var fourCC: String {
        let n = UInt32(bitPattern: status)
        let bytes = [UInt8((n >> 24) & 0xFF), UInt8((n >> 16) & 0xFF), UInt8((n >> 8) & 0xFF), UInt8(n & 0xFF)]
        guard bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) else { return "" }
        return "'" + String(decoding: bytes, as: UTF8.self) + "'"
    }
}

@inline(__always)
func check(_ status: OSStatus, _ operation: String) throws {
    guard status == noErr else { throw CoreAudioError(status: status, operation: operation) }
}

/// Pomocné funkce pro čtení vlastností Core Audio objektů.
/// V Core Audio je všechno "objekt" s číselným ID (systém, zařízení, procesy, tapy)
/// a data se čtou přes adresu vlastnosti (selector + scope + element).
extension AudioObjectID {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static let unknown = AudioObjectID(kAudioObjectUnknown)

    var isValid: Bool { self != AudioObjectID.unknown }

    static func address(_ selector: AudioObjectPropertySelector,
                        scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    /// Přečte vlastnost pevné velikosti (UInt32, pid_t, AudioObjectID, struktura...).
    func read<T>(_ selector: AudioObjectPropertySelector, defaultValue: T) throws -> T {
        var address = AudioObjectID.address(selector)
        var size = UInt32(MemoryLayout<T>.size)
        var value = defaultValue
        // Explicitní ukazatel na bajty proměnné (místo &value), aby kompilátor nevaroval.
        let status = withUnsafeMutableBytes(of: &value) { bytes in
            AudioObjectGetPropertyData(self, &address, 0, nil, &size, bytes.baseAddress!)
        }
        try check(status, "Čtení vlastnosti \(selector)")
        return value
    }

    /// Přečte vlastnost typu CFString (Core Audio ji vrací "retained", my ji uvolníme).
    func readString(_ selector: AudioObjectPropertySelector) throws -> String {
        var address = AudioObjectID.address(selector)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>? = nil
        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(self, &address, 0, nil, &size, pointer)
        }
        try check(status, "Čtení textu \(selector)")
        guard let value else { throw CoreAudioError(status: -1, operation: "Prázdný text \(selector)") }
        return value.takeRetainedValue() as String
    }

    /// Přečte seznam ID objektů (např. všechny procesy, které používají zvuk).
    func readObjectList(_ selector: AudioObjectPropertySelector) throws -> [AudioObjectID] {
        var address = AudioObjectID.address(selector)
        var size: UInt32 = 0
        try check(AudioObjectGetPropertyDataSize(self, &address, 0, nil, &size), "Velikost seznamu \(selector)")
        let stride = MemoryLayout<AudioObjectID>.stride
        var list = [AudioObjectID](repeating: .unknown, count: Int(size) / stride)
        guard !list.isEmpty else { return [] }
        try check(AudioObjectGetPropertyData(self, &address, 0, nil, &size, &list), "Čtení seznamu \(selector)")
        return Array(list.prefix(Int(size) / stride))
    }

    // MARK: - Konkrétní vlastnosti

    static func defaultOutputDevice() throws -> AudioDeviceID {
        try AudioObjectID.system.read(kAudioHardwarePropertyDefaultOutputDevice, defaultValue: AudioDeviceID.unknown)
    }

    func deviceUID() throws -> String {
        try readString(kAudioDevicePropertyDeviceUID)
    }

    /// Všechny procesy, které mají otevřené spojení s Core Audio (macOS 14+).
    static func audioProcessObjects() throws -> [AudioObjectID] {
        try AudioObjectID.system.readObjectList(kAudioHardwarePropertyProcessObjectList)
    }

    func processPID() throws -> pid_t {
        try read(kAudioProcessPropertyPID, defaultValue: pid_t(0))
    }

    func processBundleID() -> String? {
        guard let id = try? readString(kAudioProcessPropertyBundleID), !id.isEmpty else { return nil }
        return id
    }

    /// true = proces právě teď posílá zvuk na výstup (hraje).
    func processIsRunningOutput() -> Bool {
        ((try? read(kAudioProcessPropertyIsRunningOutput, defaultValue: UInt32(0))) ?? 0) != 0
    }

    func tapFormat() throws -> AudioStreamBasicDescription {
        try read(kAudioTapPropertyFormat, defaultValue: AudioStreamBasicDescription())
    }
}
