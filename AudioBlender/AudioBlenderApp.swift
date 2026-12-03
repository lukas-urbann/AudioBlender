import SwiftUI

/// Vstupní bod aplikace (obdoba `Main` / první scény v Unity).
///
/// `MenuBarExtra` = ikona v pravém horním panelu (menu bar). Styl `.window`
/// znamená, že po kliknutí se otevře malé okno s naším SwiftUI obsahem.
/// Aplikace nemá ikonu v Docku, protože v Info.plist je `LSUIElement = YES`.
@main
struct AudioBlenderApp: App {
    @StateObject private var model = MixerModel()

    var body: some Scene {
        MenuBarExtra("AudioBlender", systemImage: "slider.vertical.3") {
            MixerView()
                .environmentObject(model)
        }
        .menuBarExtraStyle(.window)
    }
}
