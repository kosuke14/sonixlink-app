import SwiftUI
import UIKit

struct MiniPlayerBar: View {
    @ObservedObject var model: SonixLinkModel
    let onOpen: () -> Void

    var body: some View {
        HStack(spacing: 10) {
            Button(action: onOpen) {
                HStack(spacing: 10) {
                    CurrentArtwork(model: model, size: 42)
                    VStack(alignment: .leading, spacing: 2) {
                        Text(model.state.hasTrack
                             ? (model.state.title.isEmpty ? URL(fileURLWithPath: model.state.path).lastPathComponent : model.state.title)
                             : L10n.string("Nothing playing"))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.primary)
                            .lineLimit(1)
                        Text([model.state.artist, model.state.album].filter { !$0.isEmpty }.joined(separator: " · "))
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityLabel(L10n.string("Open now playing"))

            Spacer(minLength: 2)
            Button { model.previousTrack() } label: {
                Image(systemName: "backward.end.fill")
                    .font(.body)
                    .frame(width: 34, height: 42)
            }
            .accessibilityLabel(L10n.string("Previous"))
            Button { model.togglePlayback() } label: {
                Image(systemName: model.state.isPlaying ? "pause.fill" : "play.fill")
                    .font(.title3)
                    .frame(width: 42, height: 42)
            }
            .accessibilityLabel(L10n.string(model.state.isPlaying ? "Pause" : "Play"))
            Button { model.nextTrack() } label: {
                Image(systemName: "forward.end.fill")
                    .font(.body)
                    .frame(width: 34, height: 42)
            }
            .accessibilityLabel(L10n.string("Next"))
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .adaptiveGlass(in: RoundedRectangle(cornerRadius: 18, style: .continuous))
        .overlay(alignment: .top) { Divider().padding(.horizontal, 14) }
        .tint(model.accentColor)
    }
}

struct CurrentArtwork: View {
    @ObservedObject var model: SonixLinkModel
    let size: CGFloat

    var body: some View {
        Group {
            if let image = model.currentArtworkImage {
                Image(uiImage: image).resizable().scaledToFill()
            } else {
                Image(systemName: "music.note")
                    .font(.title3)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .frame(width: size, height: size)
        .background(Color(uiColor: .tertiarySystemFill))
        .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
        .accessibilityHidden(true)
    }
}

struct NowPlayingView: View {
    @ObservedObject var model: SonixLinkModel
    let showQueue: () -> Void
    @State private var seeking = false
    @State private var seekDraft = 0.0
    @State private var editingVolume = false
    @State private var volumeDraft = 0.0

    private var duration: Double { Double(max(1, model.state.duration)) }

    var body: some View {
        ScrollView {
            VStack(spacing: 24) {
                CurrentArtwork(model: model, size: min(UIScreen.main.bounds.width - 64, 340))
                    .shadow(color: .black.opacity(0.15), radius: 18, y: 8)
                    .padding(.top, 16)

                VStack(spacing: 6) {
                    Text(model.state.hasTrack
                         ? (model.state.title.isEmpty ? URL(fileURLWithPath: model.state.path).lastPathComponent : model.state.title)
                         : L10n.string("Nothing playing"))
                        .font(.title2.bold())
                        .multilineTextAlignment(.center)
                    Text([model.state.artist, model.state.album].filter { !$0.isEmpty }.joined(separator: " — "))
                        .font(.body)
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                    let format = formatDescription
                    if !format.isEmpty {
                        Text(format)
                            .font(.caption)
                            .foregroundStyle(.tertiary)
                    }
                }
                .padding(.horizontal, 18)
                .padding(.vertical, 14)
                .adaptiveGlass(in: RoundedRectangle(cornerRadius: 22, style: .continuous))

                VStack(spacing: 4) {
                    Slider(
                        value: Binding(
                            get: { seeking ? seekDraft : Double(model.state.position) },
                            set: { seekDraft = $0; seeking = true }
                        ),
                        in: 0...duration,
                        onEditingChanged: { editing in
                            seeking = editing
                            if !editing { model.seek(to: Int(seekDraft)) }
                        }
                    )
                    .tint(model.accentColor)
                    HStack {
                        Text(PlaybackTime.string(seeking ? Int(seekDraft) : model.state.position))
                        Spacer()
                        Text(PlaybackTime.string(model.state.duration))
                    }
                    .font(.caption.monospacedDigit())
                    .foregroundStyle(.secondary)
                }
                .padding(.horizontal, 12)

                HStack(spacing: 30) {
                    Button { model.nextMode() } label: {
                        Image(systemName: model.state.mode.symbol)
                            .font(.title3)
                            .foregroundStyle(model.state.mode == .normal ? Color.secondary : model.accentColor)
                    }
                    .accessibilityLabel(L10n.format("Playback mode: %@", model.state.mode.title))
                    Button { model.toggleFavourite() } label: {
                        Image(systemName: model.state.favourite ? "star.fill" : "star")
                            .font(.title3)
                            .foregroundStyle(model.state.favourite ? Color.yellow : Color.secondary)
                    }
                    .disabled(!model.state.hasTrack)
                    .accessibilityLabel(L10n.string("Favourite"))
                    Button(action: showQueue) {
                        Image(systemName: "list.bullet")
                            .font(.title3)
                            .foregroundStyle(.secondary)
                    }
                    .accessibilityLabel(L10n.string("Queue"))
                }
                .padding(.horizontal, 22)
                .padding(.vertical, 12)
                .adaptiveGlass(in: Capsule(), fallback: .thin)

                HStack(spacing: 36) {
                    Button { model.previousTrack() } label: {
                        Image(systemName: "backward.end.fill").font(.title2)
                    }
                    Button { model.togglePlayback() } label: {
                        Image(systemName: model.state.isPlaying ? "pause.fill" : "play.fill")
                            .font(.system(size: 30, weight: .semibold))
                            .frame(width: 68, height: 68)
                            .background(model.accentColor, in: Circle())
                            .foregroundStyle(.white)
                    }
                    Button { model.nextTrack() } label: {
                        Image(systemName: "forward.end.fill").font(.title2)
                    }
                }
                .buttonStyle(.plain)
                .tint(model.accentColor)
                .padding(.horizontal, 22)
                .padding(.vertical, 14)
                .adaptiveGlass(in: Capsule())

                HStack(spacing: 12) {
                    Image(systemName: "speaker.fill").foregroundStyle(.secondary)
                    Slider(
                        value: Binding(
                            get: { editingVolume ? volumeDraft : Double(model.state.volume) },
                            set: { volumeDraft = $0; editingVolume = true }
                        ),
                        in: 0...100,
                        onEditingChanged: { editing in
                            editingVolume = editing
                            if !editing { model.setVolume(Int(volumeDraft)) }
                        }
                    )
                    .tint(model.accentColor)
                    Image(systemName: "speaker.wave.3.fill").foregroundStyle(.secondary)
                }
                .padding(.horizontal, 16)
                .padding(.vertical, 12)
                .adaptiveGlass(in: Capsule(), fallback: .thin)
                .padding(.bottom, 24)
            }
            .frame(maxWidth: .infinity)
            .padding(.horizontal, 20)
        }
        .background(Color(uiColor: .systemGroupedBackground))
        .navigationTitle(L10n.string("Now Playing"))
        .navigationBarTitleDisplayMode(.inline)
        .onChange(of: model.state.position) { newValue in
            if !seeking { seekDraft = Double(newValue) }
        }
        .onChange(of: model.state.volume) { newValue in
            if !editingVolume { volumeDraft = Double(newValue) }
        }
        .onAppear {
            seekDraft = Double(model.state.position)
            volumeDraft = Double(model.state.volume)
        }
    }

    private var formatDescription: String {
        var parts: [String] = []
        if model.state.sampleRate > 0 {
            let rate = Double(model.state.sampleRate) / 1_000
            parts.append(String(format: "%.1f kHz", rate))
        }
        if model.state.bits > 0 { parts.append("\(model.state.bits)-bit") }
        if model.state.bitrate > 0 && !model.state.lossless { parts.append("\(model.state.bitrate) kbps") }
        if model.state.lossless { parts.append(L10n.string("Lossless")) }
        return parts.joined(separator: " · ")
    }
}

struct QueueView: View {
    @ObservedObject var model: SonixLinkModel
    @State private var window: QueueWindow?
    @State private var entries: [QueueEntry] = []
    @State private var signature = ""
    @State private var loading = true

    var body: some View {
        List {
            ForEach(entries) { entry in
                Button {
                    model.playQueueIndex(entry.index)
                } label: {
                    HStack(spacing: 12) {
                        if window.map({ entry.index == $0.position }) == true {
                            Image(systemName: "speaker.wave.2.fill")
                                .foregroundStyle(model.accentColor)
                                .frame(width: 22)
                        } else {
                            Text(String(entry.index + 1))
                                .font(.caption.monospacedDigit())
                                .foregroundStyle(.secondary)
                                .frame(width: 22)
                        }
                        VStack(alignment: .leading, spacing: 3) {
                            Text(entry.row?.title ?? URL(fileURLWithPath: entry.path).lastPathComponent)
                                .font(.body)
                                .foregroundStyle(.primary)
                                .lineLimit(1)
                            if let row = entry.row, !row.subtitle.isEmpty {
                                Text(row.subtitle)
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        Spacer()
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
        .listStyle(.plain)
        .overlay {
            if entries.isEmpty && !loading {
                Text(L10n.string("The queue is empty."))
                    .foregroundStyle(.secondary)
            } else if loading && entries.isEmpty {
                ProgressView().tint(model.accentColor)
            }
        }
        .navigationTitle(L10n.string("Queue"))
        .navigationBarTitleDisplayMode(.inline)
        .task {
            while !Task.isCancelled {
                await reload()
                try? await Task.sleep(nanoseconds: 1_500_000_000)
            }
        }
        .refreshable { await reload(force: true) }
    }

    @MainActor
    private func reload(force: Bool = false) async {
        guard let snapshot = await model.queueEntries() else {
            loading = false
            return
        }
        let newWindow = snapshot.0
        let newSignature = "\(newWindow.count)|\(newWindow.position)|\(newWindow.first)|\(newWindow.paths.joined(separator: "|"))"
        if force || newSignature != signature {
            window = newWindow
            entries = snapshot.1
            signature = newSignature
        }
        loading = false
    }
}

enum PlaybackTime {
    static func string(_ seconds: Int) -> String {
        guard seconds > 0 else { return "0:00" }
        let value = max(0, seconds)
        let minutes = value / 60
        if minutes >= 60 {
            return String(format: "%d:%02d:%02d", minutes / 60, minutes % 60, value % 60)
        }
        return String(format: "%d:%02d", minutes, value % 60)
    }
}
