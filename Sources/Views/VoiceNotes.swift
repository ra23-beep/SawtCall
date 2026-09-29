import AVFoundation
import ImSDK_Plus
import SwiftUI
import UIKit

/// Records a voice note (AAC, mono) to a temp file; the bytes get encrypted before upload.
final class VoiceRecorder: NSObject, ObservableObject {
    @Published private(set) var isRecording = false
    @Published private(set) var elapsed: TimeInterval = 0
    @Published private(set) var levels: [CGFloat] = Array(repeating: 0.1, count: 28)

    static let maxDuration: TimeInterval = 300
    private var recorder: AVAudioRecorder?
    private var timer: Timer?
    private var url: URL?
    private var wantsRecording = false

    func start() {
        guard !isRecording else { return }
        wantsRecording = true
        AVAudioSession.sharedInstance().requestRecordPermission { granted in
            DispatchQueue.main.async {
                guard granted, self.wantsRecording else { return }
                self.begin()
            }
        }
    }

    private func begin() {
        let session = AVAudioSession.sharedInstance()
        do {
            try session.setCategory(.playAndRecord, mode: .default, options: [.defaultToSpeaker, .allowBluetooth])
            try session.setActive(true)
        } catch { return }

        let url = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".m4a")
        let settings: [String: Any] = [
            AVFormatIDKey: kAudioFormatMPEG4AAC,
            AVSampleRateKey: 22050,
            AVNumberOfChannelsKey: 1,
            AVEncoderBitRateKey: 32000,
            AVEncoderAudioQualityKey: AVAudioQuality.high.rawValue,
        ]
        guard let recorder = try? AVAudioRecorder(url: url, settings: settings) else { return }
        recorder.isMeteringEnabled = true
        recorder.record(forDuration: Self.maxDuration)
        self.recorder = recorder
        self.url = url
        elapsed = 0
        levels = Array(repeating: 0.1, count: levels.count)
        isRecording = true
        UIImpactFeedbackGenerator(style: .medium).impactOccurred()

        timer = Timer.scheduledTimer(withTimeInterval: 0.08, repeats: true) { [weak self] _ in
            guard let self, let recorder = self.recorder else { return }
            recorder.updateMeters()
            let db = recorder.averagePower(forChannel: 0)            // -160...0
            let level = CGFloat(max(0.08, min(1, pow(10, db / 40))))
            self.levels.removeFirst()
            self.levels.append(level)
            self.elapsed = recorder.currentTime
        }
    }

    /// Stops and returns the recording (nil if too short / cancelled).
    func finish() -> (data: Data, duration: TimeInterval)? {
        wantsRecording = false
        guard isRecording, let recorder = self.recorder, let url = self.url else { cleanup(); return nil }
        let duration = recorder.currentTime > 0 ? recorder.currentTime : elapsed
        recorder.stop()
        let data = try? Data(contentsOf: url)
        cleanup()
        guard let data, duration >= 0.7 else { return nil }
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        return (data, duration)
    }

    func cancel() {
        wantsRecording = false
        recorder?.stop()
        cleanup()
        UINotificationFeedbackGenerator().notificationOccurred(.warning)
    }

    private func cleanup() {
        timer?.invalidate()
        timer = nil
        if let url { try? FileManager.default.removeItem(at: url) }
        recorder = nil
        url = nil
        isRecording = false
        try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    }
}

/// Plays one decrypted voice note at a time, straight from memory.
final class VoicePlayer: NSObject, ObservableObject, AVAudioPlayerDelegate {
    static let shared = VoicePlayer()

    @Published private(set) var playingID: String?
    @Published private(set) var progress: Double = 0
    private var player: AVAudioPlayer?
    private var timer: Timer?

    func toggle(id: String, data: Data) {
        if playingID == id { stop(); return }
        stop()
        let session = AVAudioSession.sharedInstance()
        if session.category != .playAndRecord {   // leave the session alone during a call
            try? session.setCategory(.playback, mode: .spokenAudio)
            try? session.setActive(true)
        }
        guard let player = try? AVAudioPlayer(data: data) else { return }
        player.delegate = self
        player.play()
        self.player = player
        playingID = id
        timer = Timer.scheduledTimer(withTimeInterval: 0.05, repeats: true) { [weak self] _ in
            guard let self, let player = self.player, player.duration > 0 else { return }
            self.progress = player.currentTime / player.duration
        }
    }

    func stop() {
        timer?.invalidate()
        timer = nil
        player?.stop()
        player = nil
        playingID = nil
        progress = 0
    }

    func audioPlayerDidFinishPlaying(_ player: AVAudioPlayer, successfully flag: Bool) {
        stop()
    }
}

struct VoiceBubble: View {
    @EnvironmentObject var chat: ChatService
    @ObservedObject private var player = VoicePlayer.shared
    let id: String
    let raw: V2TIMMessage?
    let fileKey: String
    let duration: Double
    let isSelf: Bool
    @State private var loading = false
    @State private var failed = false

    private var isPlaying: Bool { player.playingID == id }

    /// Stable pseudo-waveform per message.
    private var bars: [CGFloat] {
        var seed = UInt64(bitPattern: Int64(id.hashValue))
        return (0..<26).map { _ in
            seed = seed &* 6364136223846793005 &+ 1442695040888963407
            return 0.25 + CGFloat((seed >> 33) % 75) / 100
        }
    }

    var body: some View {
        HStack(spacing: 10) {
            Button(action: play) {
                ZStack {
                    Circle().fill(isSelf ? Color.white.opacity(0.25) : Theme.green.opacity(0.15))
                    if loading {
                        ProgressView().tint(isSelf ? .white : Theme.green)
                    } else {
                        Image(systemName: failed ? "exclamationmark" : (isPlaying ? "pause.fill" : "play.fill"))
                            .font(.system(size: 16, weight: .bold))
                            .foregroundColor(isSelf ? .white : Theme.green)
                    }
                }
                .frame(width: 38, height: 38)
            }
            .buttonStyle(.borderless)

            HStack(alignment: .center, spacing: 2) {
                ForEach(Array(bars.enumerated()), id: \.offset) { index, height in
                    let played = isPlaying && Double(index) / Double(bars.count) <= player.progress
                    Capsule()
                        .fill(isSelf ? Color.white.opacity(played ? 1 : 0.5) : (played ? Theme.green : Color.secondary.opacity(0.5)))
                        .frame(width: 3, height: 26 * height)
                }
            }
            .frame(height: 28)
            .animation(.linear(duration: 0.05), value: player.progress)

            Text(TimeInterval(duration).callDuration)
                .font(.caption.monospacedDigit())
                .foregroundColor(isSelf ? .white.opacity(0.85) : .secondary)
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(
            RoundedRectangle(cornerRadius: 20, style: .continuous)
                .fill(isSelf ? AnyShapeStyle(Theme.gradient) : AnyShapeStyle(Color(.secondarySystemBackground)))
        )
        .environment(\.layoutDirection, .leftToRight)
    }

    private func play() {
        if isPlaying { player.stop(); return }
        guard let raw, !loading else { return }
        loading = true
        failed = false
        chat.fileData(for: raw, fileKey: fileKey) { data in
            DispatchQueue.main.async {
                loading = false
                guard let data else { failed = true; return }
                player.toggle(id: id, data: data)
            }
        }
    }
}

/// Shown over the input bar while holding the mic.
struct RecordingBar: View {
    @ObservedObject var recorder: VoiceRecorder
    let cancelling: Bool
    @State private var blink = false

    var body: some View {
        HStack(spacing: 10) {
            Circle()
                .fill(Color.red)
                .frame(width: 10, height: 10)
                .opacity(blink ? 0.2 : 1)
                .animation(.easeInOut(duration: 0.6).repeatForever(), value: blink)
                .onAppear { blink = true }
            Text(recorder.elapsed.callDuration)
                .font(.subheadline.monospacedDigit())
            HStack(spacing: 2) {
                ForEach(Array(recorder.levels.enumerated()), id: \.offset) { _, level in
                    Capsule()
                        .fill(cancelling ? Color.red : Theme.green)
                        .frame(width: 3, height: max(4, 26 * level))
                }
            }
            .frame(height: 28)
            .animation(.easeOut(duration: 0.08), value: recorder.levels)
            .environment(\.layoutDirection, .leftToRight)
            Spacer()
            Text(cancelling ? "اتركه للإلغاء" : "اسحب لفوق للإلغاء ↑")
                .font(.caption)
                .foregroundColor(cancelling ? .red : .secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 10)
        .background(Capsule().fill(Color(.secondarySystemBackground)))
    }
}
