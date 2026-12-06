import CoreAudio
import Foundation

// Core Audio error with a readable message (OSStatus is often a four-character code like 'who?').
struct CoreAudioError: LocalizedError {
    let status: OSStatus
    let operation: String

    // The process (or device) went away before we could use it.
    var isStaleObject: Bool {
        status == OSStatus(kAudioHardwareBadObjectError)
    }

    var errorDescription: String? {
        let code = UInt32(bitPattern: status).fourCharacterCode.map { " '\($0)'" } ?? ""
        return "\(operation) failed (OSStatus \(status)\(code))"
    }
}

extension UInt32 {
    // Core Audio packs four ASCII characters into many of its numbers, e.g. 'dOut' or '!obj'.
    var fourCharacterCode: String? {
        let bytes: [UInt8] = [
            UInt8((self >> 24) & 0xFF),
            UInt8((self >> 16) & 0xFF),
            UInt8((self >> 8) & 0xFF),
            UInt8(self & 0xFF),
        ]

        guard bytes.allSatisfy({ $0 >= 32 && $0 < 127 }) else { return nil }

        return String(decoding: bytes, as: UTF8.self)
    }

    // Readable name of a property selector for error messages.
    var selectorName: String {
        fourCharacterCode.map { "'\($0)'" } ?? String(self)
    }
}

func throwIfFailed(_ status: OSStatus, _ operation: String) throws {
    guard status == noErr else {
        throw CoreAudioError(status: status, operation: operation)
    }
}

// Every Core Audio thing (system, device, process, tap) is an object with a numeric ID.
extension AudioObjectID {
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static let unknown = AudioObjectID(kAudioObjectUnknown)

    var isValid: Bool {
        self != AudioObjectID.unknown
    }

    static func propertyAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    // MARK: - Generic readers

    func readValue<T>(_ selector: AudioObjectPropertySelector, defaultValue: T) throws -> T {
        var address = AudioObjectID.propertyAddress(selector)
        var size = UInt32(MemoryLayout<T>.size)
        var value = defaultValue

        let status = withUnsafeMutableBytes(of: &value) { bytes in
            AudioObjectGetPropertyData(self, &address, 0, nil, &size, bytes.baseAddress!)
        }
        try throwIfFailed(status, "Reading property \(selector.selectorName)")

        return value
    }

    func readString(_ selector: AudioObjectPropertySelector) throws -> String {
        var address = AudioObjectID.propertyAddress(selector)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>? = nil

        let status = withUnsafeMutablePointer(to: &value) { pointer in
            AudioObjectGetPropertyData(self, &address, 0, nil, &size, pointer)
        }
        try throwIfFailed(status, "Reading string \(selector.selectorName)")

        guard let value else {
            throw CoreAudioError(status: -1, operation: "Reading empty string \(selector.selectorName)")
        }

        // Core Audio hands us a retained CFString, so we take ownership of it.
        return value.takeRetainedValue() as String
    }

    func readObjectList(_ selector: AudioObjectPropertySelector) throws -> [AudioObjectID] {
        var address = AudioObjectID.propertyAddress(selector)
        var size: UInt32 = 0

        let sizeStatus = AudioObjectGetPropertyDataSize(self, &address, 0, nil, &size)
        try throwIfFailed(sizeStatus, "Reading list size \(selector.selectorName)")

        let stride = MemoryLayout<AudioObjectID>.stride
        let capacity = Int(size) / stride
        guard capacity > 0 else { return [] }

        var list = [AudioObjectID](repeating: .unknown, count: capacity)
        let dataStatus = AudioObjectGetPropertyData(self, &address, 0, nil, &size, &list)
        try throwIfFailed(dataStatus, "Reading list \(selector.selectorName)")

        let actualCount = Int(size) / stride
        return Array(list.prefix(actualCount))
    }

    // MARK: - System

    static func defaultOutputDevice() throws -> AudioDeviceID {
        try AudioObjectID.system.readValue(
            kAudioHardwarePropertyDefaultOutputDevice,
            defaultValue: AudioDeviceID.unknown
        )
    }

    // All processes that have a Core Audio connection (macOS 14+).
    static func audioProcessObjects() throws -> [AudioObjectID] {
        try AudioObjectID.system.readObjectList(kAudioHardwarePropertyProcessObjectList)
    }

    // MARK: - Device

    func deviceUID() throws -> String {
        try readString(kAudioDevicePropertyDeviceUID)
    }

    // MARK: - Process

    func processID() throws -> pid_t {
        try readValue(kAudioProcessPropertyPID, defaultValue: pid_t(0))
    }

    func processBundleID() -> String? {
        guard let bundleID = try? readString(kAudioProcessPropertyBundleID), !bundleID.isEmpty else {
            return nil
        }
        return bundleID
    }

    func isProcessPlayingAudio() -> Bool {
        let runningFlag = try? readValue(kAudioProcessPropertyIsRunningOutput, defaultValue: UInt32(0))
        return (runningFlag ?? 0) != 0
    }
}
