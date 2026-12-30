import AVFoundation
import SwiftUI

/// Drops down over the picture: what is on, and what the stream is made of. A view of its own
/// so the numbers, which change twice a second, redraw nothing else.
struct StreamDetails: View {
    @Environment(Library.self) private var library

    private var player: PlayerController { library.player }

    var body: some View {
        VStack(alignment: .leading, spacing: 30) {
            if let channel = library.watching {
                VStack(alignment: .leading, spacing: 8) {
                    Text(channel.name).font(.title3).bold().lineLimit(1)
                    if let server = library.serverName(of: channel) { Text(server).font(.caption).foregroundStyle(.secondary) }
                    if let now = library.guide.now(channel) {
                        Text("\(now.timeSpan)   \(now.title)").font(.callout).lineLimit(1)
                        if !now.summary.isEmpty {
                            Text(now.summary).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                        }
                    } else if let notes = channel.notes {
                        Text(notes).font(.caption).foregroundStyle(.secondary).lineLimit(3)
                    }
                }
            }
            HStack(alignment: .top, spacing: 50) {
                column("Video", video)
                column("Audio", audio)
                column("Connection", connection)
            }
        }
        .padding(.horizontal, 80)
        .padding(.top, 60)
        .padding(.bottom, 50)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.black.opacity(0.82))
        .environment(\.colorScheme, .dark)
    }

    private typealias Row = (name: String, value: String?)

    private var video: [Row] {
        [("Resolution", player.videoWidth > 0 ? "\(player.videoWidth) × \(player.videoHeightValue)" : nil),
         ("Frame rate", player.videoFPS > 0 ? String(format: "%.4g fps", player.videoFPS) : nil),
         ("Codec", player.videoCodec),
         ("Bitrate", bitrate(player.videoBitrate)),
         ("Dynamic range", player.format.dynamicRange),
         ("Decoding", player.format.decoderLabel),
         ("Dropped frames", "\(player.droppedFrames)")]
    }

    private var audio: [Row] {
        [("Codec", player.audioCodec),
         ("Channels", channels(player.audioChannels)),
         ("Sample rate", player.format.sampleRate > 0
             ? String(format: "%.4g kHz", Double(player.format.sampleRate) / 1000) : nil),
         ("Bitrate", bitrate(player.audioBitrate)),
         ("Track", player.audioTracks.first(where: \.selected)?.title),
         ("Output", AVAudioSession.sharedInstance().currentRoute.outputs.first?.portName),
         ("Sync offset", player.engine == .mpv ? String(format: "%+.0f ms", player.syncOffset * 1000) : nil),
         ("Subtitles", player.subtitleTracks.first(where: \.selected)?.title ?? "Off")]
    }

    private var connection: [Row] {
        [("Player", player.engine.label),
         ("Quality", health),
         ("Download", bitrate(player.downloadSpeedBytesPerSec * 8)),
         ("Buffer", String(format: "%.1f s", player.bufferSeconds)),
         ("Buffer setting", player.bufferProfileDisplayLabel),
         ("Format", player.format.containerLabel),
         ("Server", player.activeChannel?.url.host)]
    }

    private var health: String {
        switch player.streamHealth {
        case .good: return "Good"
        case .fair: return "Fair"
        case .poor: return "Poor"
        }
    }

    private func column(_ title: String, _ rows: [Row]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title).font(.headline)
            ForEach(rows.filter { $0.value != nil }, id: \.name) { row in
                HStack(alignment: .firstTextBaseline) {
                    Text(row.name).foregroundStyle(.secondary)
                    Spacer(minLength: 16)
                    Text(row.value ?? "").monospacedDigit().lineLimit(1)
                }
                .font(.caption)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private func bitrate(_ bitsPerSecond: Double) -> String? {
        guard bitsPerSecond > 0 else { return nil }
        return bitsPerSecond >= 1_000_000 ? String(format: "%.1f Mbps", bitsPerSecond / 1_000_000)
            : String(format: "%.0f kbps", bitsPerSecond / 1000)
    }

    private func channels(_ count: Int64) -> String? {
        switch count {
        case ...0: return nil
        case 1: return "Mono"
        case 2: return "Stereo"
        case 6: return "5.1"
        case 8: return "7.1"
        default: return "\(count)"
        }
    }
}
