import AVFoundation
import AVKit
import ImSDK_Plus
import PhotosUI
import SwiftUI
import UniformTypeIdentifiers

/// A video picked for sending, already compressed and ready to encrypt.
struct PreparedVideo {
    let data: Data
    let width: Double
    let height: Double
    let duration: Double
    let thumbnail: String?   // tiny JPEG (base64) shown before the video is downloaded
}

enum VideoPrep {
    /// Tencent's file limit is 100 MB; stay under it after encryption overhead.
    static let maxBytes = 95 * 1024 * 1024

    /// Re-encodes to 720p MP4 so videos stay small, then reads size/duration/thumbnail.
    static func prepare(_ source: URL, completion: @escaping (PreparedVideo?, String?) -> Void) {
        let asset = AVURLAsset(url: source)
        let out = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".mp4")
        guard let export = AVAssetExportSession(asset: asset, presetName: AVAssetExportPreset1280x720) else {
            completion(nil, "تعذّر تجهيز الفيديو")
            return
        }
        export.outputURL = out
        export.outputFileType = .mp4
        export.shouldOptimizeForNetworkUse = true
        export.exportAsynchronously {
            defer {
                try? FileManager.default.removeItem(at: out)
                try? FileManager.default.removeItem(at: source)
            }
            guard export.status == .completed, let data = try? Data(contentsOf: out) else {
                DispatchQueue.main.async { completion(nil, "تعذّر ضغط الفيديو") }
                return
            }
            guard data.count <= maxBytes else {
                DispatchQueue.main.async { completion(nil, "الفيديو كبير، الحد 95 ميجا بعد الضغط") }
                return
            }
            let result = AVURLAsset(url: out)
            var size = CGSize(width: 16, height: 9)
            if let track = result.tracks(withMediaType: .video).first {
                let s = track.naturalSize.applying(track.preferredTransform)
                size = CGSize(width: abs(s.width), height: abs(s.height))
            }
            let thumb = thumbnail(result)
            let video = PreparedVideo(data: data, width: Double(size.width), height: Double(size.height),
                                      duration: result.duration.seconds.isFinite ? result.duration.seconds : 0,
                                      thumbnail: thumb)
            DispatchQueue.main.async { completion(video, nil) }
        }
    }

    private static func thumbnail(_ asset: AVAsset) -> String? {
        let generator = AVAssetImageGenerator(asset: asset)
        generator.appliesPreferredTrackTransform = true
        generator.maximumSize = CGSize(width: 120, height: 120)
        guard let cg = try? generator.copyCGImage(at: CMTime(seconds: 0.2, preferredTimescale: 600), actualTime: nil),
              let jpeg = UIImage(cgImage: cg).jpegData(compressionQuality: 0.4)
        else { return nil }
        return jpeg.base64EncodedString()
    }
}

/// Photo library picker for images and videos.
struct MediaPicker: UIViewControllerRepresentable {
    enum Picked { case image(UIImage), video(URL) }
    let onPick: (Picked) -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.filter = .any(of: [.images, .videos])
        config.selectionLimit = 1
        config.preferredAssetRepresentationMode = .compatible
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onPick: (Picked) -> Void
        init(onPick: @escaping (Picked) -> Void) { self.onPick = onPick }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            guard let provider = results.first?.itemProvider else { return }
            if provider.hasItemConformingToTypeIdentifier(UTType.movie.identifier) {
                provider.loadFileRepresentation(forTypeIdentifier: UTType.movie.identifier) { url, _ in
                    guard let url else { return }
                    // The system deletes `url` when this returns, so copy it first.
                    let copy = FileManager.default.temporaryDirectory
                        .appendingPathComponent(UUID().uuidString + "." + url.pathExtension)
                    guard (try? FileManager.default.copyItem(at: url, to: copy)) != nil else { return }
                    DispatchQueue.main.async { self.onPick(.video(copy)) }
                }
            } else if provider.canLoadObject(ofClass: UIImage.self) {
                provider.loadObject(ofClass: UIImage.self) { object, _ in
                    guard let image = object as? UIImage else { return }
                    DispatchQueue.main.async { self.onPick(.image(image)) }
                }
            }
        }
    }
}

/// Chat bubble for an encrypted video: thumbnail + play button; decrypts on tap.
struct VideoBubble: View {
    @EnvironmentObject var chat: ChatService
    let id: String
    let raw: V2TIMMessage?
    let fileKey: String
    let aspect: Double
    let duration: Double
    let thumbnail: String?
    @State private var loading = false
    @State private var failed = false
    @State private var playing: PlayableVideo?
    @State private var tempURL: URL?

    private var thumbImage: UIImage? {
        thumbnail.flatMap { Data(base64Encoded: $0) }.flatMap { UIImage(data: $0) }
    }

    var body: some View {
        let width: CGFloat = 230
        let height = min(max(width / CGFloat(max(aspect, 0.1)), 130), 320)
        Button(action: play) {
            ZStack {
                if let thumbImage {
                    Image(uiImage: thumbImage).resizable().scaledToFill().blur(radius: 1.5)
                } else {
                    Theme.gradient
                }
                Color.black.opacity(0.25)
                if loading {
                    VStack(spacing: 6) {
                        ProgressView().tint(.white)
                        Text("🔒 فك تشفير الفيديو").font(.caption2).foregroundColor(.white)
                    }
                } else {
                    Image(systemName: failed ? "exclamationmark.triangle.fill" : "play.circle.fill")
                        .font(.system(size: 50))
                        .foregroundStyle(Color.white, Color.black.opacity(0.3))
                        .shadow(radius: 6)
                }
                VStack {
                    Spacer()
                    HStack {
                        Label(TimeInterval(duration).callDuration, systemImage: "video.fill")
                            .font(.caption2.weight(.semibold).monospacedDigit())
                            .foregroundColor(.white)
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Capsule().fill(Color.black.opacity(0.45)))
                        Spacer()
                    }
                    .padding(8)
                }
                .environment(\.layoutDirection, .leftToRight)
            }
            .frame(width: width, height: height)
            .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        }
        .buttonStyle(.plain)
        .fullScreenCover(item: $playing, onDismiss: cleanup) { video in
            PlayerScreen(url: video.url)
        }
    }

    private func play() {
        guard let raw, !loading else { return }
        loading = true
        failed = false
        chat.fileData(for: raw, fileKey: fileKey) { data in
            // Decrypted copy lives only while playing, with full file protection.
            let url = FileManager.default.temporaryDirectory.appendingPathComponent("play-\(UUID().uuidString).mp4")
            let ok = data.map { (try? $0.write(to: url, options: .completeFileProtection)) != nil } ?? false
            DispatchQueue.main.async {
                loading = false
                if ok { tempURL = url; playing = PlayableVideo(url: url) } else { failed = true }
            }
        }
    }

    private func cleanup() {
        if let url = tempURL { try? FileManager.default.removeItem(at: url) }
        tempURL = nil
    }
}

struct PlayableVideo: Identifiable {
    let id = UUID()
    let url: URL
}

private struct PlayerScreen: View {
    let url: URL
    @Environment(\.dismiss) private var dismiss
    @State private var player: AVPlayer?

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            if let player {
                VideoPlayer(player: player).ignoresSafeArea()
            }
            Button {
                player?.pause()
                dismiss()
            } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 18, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Color.white.opacity(0.2)))
            }
            .padding()
        }
        .onAppear {
            try? AVAudioSession.sharedInstance().setCategory(.playback)
            let p = AVPlayer(url: url)
            player = p
            p.play()
        }
        .onDisappear { player?.pause() }
    }
}
