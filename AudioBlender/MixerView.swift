import SwiftUI

/// Okno, které se otevře po kliknutí na ikonu v menu baru.
struct MixerView: View {
    @EnvironmentObject private var model: MixerModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("AudioBlender")
                    .font(.headline)
                Spacer()
                Button {
                    model.resetAll()
                } label: {
                    Image(systemName: "arrow.counterclockwise")
                }
                .buttonStyle(.borderless)
                .help("Vrátit všem aplikacím 100 %")
            }

            Divider()

            if model.apps.isEmpty {
                VStack(spacing: 6) {
                    Image(systemName: "speaker.slash")
                        .font(.title2)
                        .foregroundStyle(.secondary)
                    Text("Právě nic nehraje")
                        .foregroundStyle(.secondary)
                }
                .frame(maxWidth: .infinity)
                .padding(.vertical, 16)
            } else {
                ForEach(model.apps) { app in
                    AppVolumeRow(app: app)
                }
            }

            if let error = model.lastError {
                Divider()
                VStack(alignment: .leading, spacing: 4) {
                    Text(error)
                        .font(.caption)
                        .foregroundStyle(.red)
                    Button("Otevřít Soukromí a zabezpečení") { model.openPrivacySettings() }
                        .font(.caption)
                        .buttonStyle(.link)
                }
            }

            Divider()

            Toggle("Spouštět po přihlášení", isOn: $model.launchAtLogin)
                .toggleStyle(.checkbox)

            HStack {
                Spacer()
                Button("Ukončit AudioBlender") { NSApp.terminate(nil) }
                    .keyboardShortcut("q")
            }
        }
        .padding(14)
        .frame(width: 320)
    }
}

/// Jeden řádek: ikona, název, tlačítko ztlumení, slider a procenta.
struct AppVolumeRow: View {
    @EnvironmentObject private var model: MixerModel
    let app: AudioApp

    private var volume: Binding<Double> {
        Binding(
            get: { Double(model.volume(for: app.id)) },
            set: { model.setVolume(Float($0), for: app.id) }
        )
    }

    var body: some View {
        let isMuted = model.isMuted(app.id)
        let percent = Int((model.volume(for: app.id) * 100).rounded())

        HStack(spacing: 10) {
            Group {
                if let icon = app.icon {
                    Image(nsImage: icon).resizable()
                } else {
                    Image(systemName: "app.dashed").resizable()
                }
            }
            .frame(width: 28, height: 28)
            .opacity(app.isPlaying ? 1 : 0.5)

            VStack(alignment: .leading, spacing: 2) {
                Text(app.name)
                    .lineLimit(1)
                    .truncationMode(.tail)

                HStack(spacing: 6) {
                    Button {
                        model.toggleMute(app.id)
                    } label: {
                        Image(systemName: isMuted ? "speaker.slash.fill" : speakerSymbol(percent))
                            .frame(width: 18)
                            .foregroundStyle(isMuted ? Color.red : Color.primary)
                    }
                    .buttonStyle(.borderless)
                    .help(isMuted ? "Zapnout zvuk" : "Ztlumit")

                    Slider(value: volume, in: 0...1)
                        .controlSize(.small)
                        .disabled(isMuted)

                    Text("\(percent) %")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .frame(width: 40, alignment: .trailing)
                }
            }
        }
    }

    private func speakerSymbol(_ percent: Int) -> String {
        switch percent {
        case 0: return "speaker.fill"
        case 1..<34: return "speaker.wave.1.fill"
        case 34..<67: return "speaker.wave.2.fill"
        default: return "speaker.wave.3.fill"
        }
    }
}
