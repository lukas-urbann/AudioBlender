import SwiftUI

/// Vstupní bod aplikace (obdoba `Main` / první scény v Unity).
///
/// Ikonu v menu baru spravuje `AppDelegate` přes AppKit (`NSStatusItem`),
/// protože SwiftUI `MenuBarExtra` neumí rozlišit levé a pravé kliknutí.
/// Aplikace nemá ikonu v Docku, protože v Info.plist je `LSUIElement = YES`.
@main
struct AudioBlenderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate

    var body: some Scene {
        // SwiftUI vyžaduje aspoň jednu scénu; žádné okno se ale neotevře.
        Settings { EmptyView() }
    }
}
