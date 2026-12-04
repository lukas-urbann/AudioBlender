import SwiftUI

// App entry point. The menu bar icon lives in AppDelegate (AppKit can tell left from right click).
@main
struct AudioBlenderApp: App
{
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    // SwiftUI needs at least one scene; this one never opens a window.
    var body: some Scene
    {
        Settings
        {
            EmptyView()
        }
    }
}
