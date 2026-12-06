import Foundation

// Whether the user allowed system audio recording. There is no public API for this, so it uses
// the private TCC framework (loaded dynamically, like AudioCap does). A denied tap gives no error,
// only silence, and with mutedWhenTapped that would silence the app completely.
enum AudioCapturePermission {
    private typealias PreflightFunction = @convention(c) (CFString, CFDictionary?) -> Int

    private static let preflight: PreflightFunction? = {
        let path = "/System/Library/PrivateFrameworks/TCC.framework/Versions/A/TCC"
        guard let handle = dlopen(path, RTLD_NOW),
              let symbol = dlsym(handle, "TCCAccessPreflight")
        else { return nil }

        return unsafeBitCast(symbol, to: PreflightFunction.self)
    }()

    // Unknown (never asked or the check is unavailable) counts as not denied, so the first tap
    // can still show the permission prompt.
    static var isDenied: Bool {
        guard let preflight else { return false }

        let deniedResult = 1
        return preflight("kTCCServiceAudioCapture" as CFString, nil) == deniedResult
    }
}
