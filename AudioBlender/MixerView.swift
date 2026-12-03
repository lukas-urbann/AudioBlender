import SwiftUI

/// Pevné rozměry okna, aby se při změně hlasitosti nic neposouvalo.
enum MixerLayout {
    static let width: CGFloat = 320
    static let padding: CGFloat = 14
    static let spacing: CGFloat = 10
    static let rowHeight: CGFloat = 48
    static let appIcon: CGFloat = 42
    static let iconBox: CGFloat = 22
    static let percentWidth: CGFloat = 44
}

/// Okno, které se otevře po kliknutí na ikonu v menu baru.
struct MixerView: View {
    @EnvironmentObject private var model: MixerModel

    var body: some View {
        VStack(alignment: .leading, spacing: MixerLayout.spacing) {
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
        }
        .padding(MixerLayout.padding)
        .frame(width: MixerLayout.width, alignment: .topLeading)
        .fixedSize(horizontal: false, vertical: true)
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

        HStack(spacing: MixerLayout.spacing) {
            Group {
                if let icon = app.icon {
                    Image(nsImage: icon).resizable()
                } else {
                    Image(systemName: "app.dashed").resizable()
                }
            }
            .frame(width: MixerLayout.appIcon, height: MixerLayout.appIcon)
            .opacity(app.isPlaying ? 1 : 0.5)

            VStack(alignment: .leading, spacing: 2) {
                Text(app.name)
                    .lineLimit(1)
                    .truncationMode(.tail)

                HStack(spacing: 6) {
                    Button {
                        model.toggleMute(app.id)
                    } label: {
                        // Varianty ikony (1–3 vlny, přeškrtnutí) mají různou šířku.
                        // Pevný rámeček zarovnaný doleva = reproduktor stojí na místě,
                        // vlny se jen dokreslují doprava a slider se neposouvá.
                        Image(systemName: isMuted ? "speaker.slash.fill" : speakerSymbol(percent))
                            .font(.system(size: 13, weight: .regular))
                            .foregroundStyle(isMuted ? Color.red : Color.primary)
                            .frame(width: MixerLayout.iconBox, height: MixerLayout.iconBox, alignment: .leading)
                            .contentShape(Rectangle())
                    }
                    .buttonStyle(.borderless)
                    .help(isMuted ? "Zapnout zvuk" : "Ztlumit")

                    Slider(value: volume, in: 0...1)
                        .controlSize(.small)
                        .disabled(isMuted)

                    Text("\(percent) %")
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .fixedSize()
                        .frame(width: MixerLayout.percentWidth, alignment: .trailing)
                }
            }
        }
        .frame(height: MixerLayout.rowHeight)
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
