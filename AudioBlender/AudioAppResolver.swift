import AppKit

// The app a process belongs to (helper processes like "Chrome Helper" map to the main app).
struct ResolvedApp {
    let id: String
    let name: String
    let icon: NSImage?
    let isBackgroundProcess: Bool
}

final class AudioAppResolver {
    private var cache: [pid_t: ResolvedApp] = [:]
    private var installedAppCache: [String: ResolvedApp?] = [:]

    func resolve(processID: pid_t, bundleID: String?) -> ResolvedApp {
        if let cachedApp = cache[processID] {
            return cachedApp
        }

        let owningApp = findOwningApp(processID: processID, bundleID: bundleID)
        let resolvedApp = makeResolvedApp(owningApp, processID: processID, bundleID: bundleID)

        cache[processID] = resolvedApp
        return resolvedApp
    }

    func forgetProcesses(except liveProcessIDs: Set<pid_t>) {
        cache = cache.filter { liveProcessIDs.contains($0.key) }
    }

    // Name and icon of an app that may not be running (for the overrides window).
    func installedApp(bundleID: String) -> ResolvedApp? {
        if let cachedApp = installedAppCache[bundleID] {
            return cachedApp
        }

        let installedApp = findInstalledApp(bundleID: bundleID)
        installedAppCache[bundleID] = installedApp
        return installedApp
    }

    private func findInstalledApp(bundleID: String) -> ResolvedApp? {
        guard let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) else { return nil }

        return ResolvedApp(
            id: bundleID,
            name: url.deletingPathExtension().lastPathComponent,
            icon: NSWorkspace.shared.icon(forFile: url.path),
            isBackgroundProcess: false
        )
    }

    // MARK: - Lookup

    private func findOwningApp(processID: pid_t, bundleID: String?) -> NSRunningApplication? {
        var app = NSRunningApplication(processIdentifier: processID)

        if let responsibleApp = findResponsibleApp(processID: processID) {
            app = responsibleApp
        }

        if app?.activationPolicy == .regular {
            return app
        }

        let helperBundleID = app?.bundleIdentifier ?? bundleID
        if let parentApp = findParentApp(helperBundleID: helperBundleID) {
            return parentApp
        }

        return app
    }

    private func findResponsibleApp(processID: pid_t) -> NSRunningApplication? {
        guard let responsibleID = responsibleProcessID(for: processID), responsibleID != processID else {
            return nil
        }
        return NSRunningApplication(processIdentifier: responsibleID)
    }

    // Fallback: "com.google.Chrome.helper" belongs to the running app "com.google.Chrome".
    private func findParentApp(helperBundleID: String?) -> NSRunningApplication? {
        guard let helperBundleID else { return nil }

        let runningApps = NSWorkspace.shared.runningApplications
        return runningApps.first { isParent($0, ofHelper: helperBundleID) }
    }

    private func isParent(_ candidate: NSRunningApplication, ofHelper helperBundleID: String) -> Bool {
        guard candidate.activationPolicy == .regular, let candidateID = candidate.bundleIdentifier else {
            return false
        }

        return helperBundleID.hasPrefix(candidateID + ".")
    }

    private func makeResolvedApp(_ app: NSRunningApplication?, processID: pid_t, bundleID: String?) -> ResolvedApp {
        let fallbackID = bundleID ?? "pid-\(processID)"
        let fallbackName = bundleID ?? "PID \(processID)"

        let id = app?.bundleIdentifier ?? fallbackID
        let name = app?.localizedName ?? fallbackName

        return ResolvedApp(
            id: id,
            name: name,
            icon: app?.icon,
            isBackgroundProcess: isBackgroundProcess(app, id: id)
        )
    }

    // Daemons and system services play UI sounds but are not apps the user knows, so they are hidden.
    // Kept: regular apps, and third-party menu bar apps. Apple menu bar parts (Control Center) are hidden.
    private func isBackgroundProcess(_ app: NSRunningApplication?, id: String) -> Bool {
        switch app?.activationPolicy {
        case .regular?:
            return false
        case .accessory?:
            return id.hasPrefix("com.apple.")
        default:
            return true
        }
    }
}

// MARK: - Responsible process

// System function (not in public headers) that Activity Monitor uses; loaded dynamically.
private typealias ResponsibilityFunction = @convention(c) (pid_t) -> pid_t

private let responsibilityFunction: ResponsibilityFunction? = {
    let defaultHandle = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT
    guard let symbol = dlsym(defaultHandle, "responsibility_get_pid_responsible_for_pid") else { return nil }

    return unsafeBitCast(symbol, to: ResponsibilityFunction.self)
}()

private func responsibleProcessID(for processID: pid_t) -> pid_t? {
    guard let function = responsibilityFunction else { return nil }

    let responsibleID = function(processID)
    return responsibleID > 0 ? responsibleID : nil
}
