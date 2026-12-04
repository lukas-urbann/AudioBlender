import CoreAudio
import Foundation

// Core Audio error with a readable message (OSStatus is often a four-character code like 'who?').
struct CoreAudioError: LocalizedError
{
    let status: OSStatus
    let operation: String

    var errorDescription: String?
    {
        return "\(operation) failed (OSStatus \(status) \(fourCharacterCode))"
    }

    private var fourCharacterCode: String
    {
        let code = UInt32(bitPattern: status)
        let bytes: [UInt8] = [
            UInt8((code >> 24) & 0xFF),
            UInt8((code >> 16) & 0xFF),
            UInt8((code >> 8) & 0xFF),
            UInt8(code & 0xFF),
        ]

        let isPrintable = bytes.allSatisfy { $0 >= 32 && $0 < 127 }
        if !isPrintable
        {
            return ""
        }

        let text = String(decoding: bytes, as: UTF8.self)
        return "'\(text)'"
    }
}

func throwIfFailed(_ status: OSStatus, _ operation: String) throws
{
    if status != noErr
    {
        throw CoreAudioError(status: status, operation: operation)
    }
}

// Every Core Audio thing (system, device, process, tap) is an object with a numeric ID.
extension AudioObjectID
{
    static let system = AudioObjectID(kAudioObjectSystemObject)
    static let unknown = AudioObjectID(kAudioObjectUnknown)

    var isValid: Bool
    {
        return self != AudioObjectID.unknown
    }

    static func propertyAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress
    {
        return AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    // MARK: - Generic readers

    func readValue<T>(_ selector: AudioObjectPropertySelector, defaultValue: T) throws -> T
    {
        var address = AudioObjectID.propertyAddress(selector)
        var size = UInt32(MemoryLayout<T>.size)
        var value = defaultValue

        let status = withUnsafeMutableBytes(of: &value)
        { bytes in
            AudioObjectGetPropertyData(self, &address, 0, nil, &size, bytes.baseAddress!)
        }
        try throwIfFailed(status, "Reading property \(selector)")

        return value
    }

    func readString(_ selector: AudioObjectPropertySelector) throws -> String
    {
        var address = AudioObjectID.propertyAddress(selector)
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        var value: Unmanaged<CFString>? = nil

        let status = withUnsafeMutablePointer(to: &value)
        { pointer in
            AudioObjectGetPropertyData(self, &address, 0, nil, &size, pointer)
        }
        try throwIfFailed(status, "Reading string \(selector)")

        guard let value else
        {
            throw CoreAudioError(status: -1, operation: "Reading empty string \(selector)")
        }

        // Core Audio hands us a retained CFString, so we take ownership of it.
        let text = value.takeRetainedValue() as String
        return text
    }

    func readObjectList(_ selector: AudioObjectPropertySelector) throws -> [AudioObjectID]
    {
        var address = AudioObjectID.propertyAddress(selector)
        var size: UInt32 = 0

        let sizeStatus = AudioObjectGetPropertyDataSize(self, &address, 0, nil, &size)
        try throwIfFailed(sizeStatus, "Reading list size \(selector)")

        let stride = MemoryLayout<AudioObjectID>.stride
        let capacity = Int(size) / stride
        if capacity == 0
        {
            return []
        }

        var list = [AudioObjectID](repeating: .unknown, count: capacity)
        let dataStatus = AudioObjectGetPropertyData(self, &address, 0, nil, &size, &list)
        try throwIfFailed(dataStatus, "Reading list \(selector)")

        let actualCount = Int(size) / stride
        return Array(list.prefix(actualCount))
    }

    // MARK: - System

    static func defaultOutputDevice() throws -> AudioDeviceID
    {
        return try AudioObjectID.system.readValue(
            kAudioHardwarePropertyDefaultOutputDevice,
            defaultValue: AudioDeviceID.unknown
        )
    }

    // All processes that have a Core Audio connection (macOS 14+).
    static func audioProcessObjects() throws -> [AudioObjectID]
    {
        return try AudioObjectID.system.readObjectList(kAudioHardwarePropertyProcessObjectList)
    }

    // MARK: - Device

    func deviceUID() throws -> String
    {
        return try readString(kAudioDevicePropertyDeviceUID)
    }

    // MARK: - Process

    func processID() throws -> pid_t
    {
        return try readValue(kAudioProcessPropertyPID, defaultValue: pid_t(0))
    }

    func processBundleID() -> String?
    {
        guard let bundleID = try? readString(kAudioProcessPropertyBundleID) else
        {
            return nil
        }

        if bundleID.isEmpty
        {
            return nil
        }

        return bundleID
    }

    func isProcessPlayingAudio() -> Bool
    {
        let runningFlag = try? readValue(kAudioProcessPropertyIsRunningOutput, defaultValue: UInt32(0))
        let isRunning = (runningFlag ?? 0) != 0
        return isRunning
    }
}
