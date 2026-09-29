import ReplayKit
import SwiftUI
import TXLiteAVSDK_TRTC
import UIKit

enum ScreenQuality: String, CaseIterable, Identifiable {
    case standard, hd, fullHD, ultra

    var id: String { rawValue }

    var title: String {
        switch self {
        case .standard: return "عادية · 540p"
        case .hd: return "عالية · 720p HD"
        case .fullHD: return "فل إتش دي · 1080p"
        case .ultra: return "أقصى جودة · 1080p بدقّة عالية"
        }
    }

    var detail: String {
        switch self {
        case .standard: return "توفّر نت، مناسبة للشبكات الضعيفة"
        case .hd: return "متوازنة، الأنسب لأغلب الحالات"
        case .fullHD: return "واضحة جداً، تحتاج نت قوي"
        case .ultra: return "أعلى وضوح يدعمه TRTC (1080p · 30fps · 6Mbps)"
        }
    }

    var icon: String {
        switch self {
        case .standard: return "tortoise.fill"
        case .hd: return "sparkles.tv"
        case .fullHD: return "4k.tv"
        case .ultra: return "bolt.fill"
        }
    }

    var encParam: TRTCVideoEncParam {
        let p = TRTCVideoEncParam()
        p.resMode = TRTCVideoResolutionMode(rawValue: 1) ?? p.resMode   // portrait
        p.enableAdjustRes = false
        switch self {
        case .standard:
            p.videoResolution = TRTCVideoResolution(rawValue: 110) ?? p.videoResolution  // 960x540
            p.videoFps = 15
            p.videoBitrate = 900
        case .hd:
            p.videoResolution = TRTCVideoResolution(rawValue: 112) ?? p.videoResolution  // 1280x720
            p.videoFps = 20
            p.videoBitrate = 1800
        case .fullHD:
            p.videoResolution = TRTCVideoResolution(rawValue: 114) ?? p.videoResolution  // 1920x1080
            p.videoFps = 30
            p.videoBitrate = 3500
        case .ultra:
            p.videoResolution = TRTCVideoResolution(rawValue: 114) ?? p.videoResolution  // 1920x1080
            p.videoFps = 30
            p.videoBitrate = 6000
        }
        p.minVideoBitrate = p.videoBitrate / 3
        return p
    }
}

/// Screen sharing inside an encrypted call. The frames travel through the same
/// TRTC room, so they're covered by the call's AES-256-GCM payload encryption.
final class ScreenShareManager: NSObject, ObservableObject {
    static let appGroup = "group.com.sawtcall.app"

    @Published private(set) var isSharing = false
    @Published private(set) var isStarting = false
    @Published private(set) var remoteSharer: String?
    @Published private(set) var quality: ScreenQuality = .hd
    /// Shows the quality sheet in the call screen.
    @Published var showPicker = false
    /// Share was requested before the other side answered; open the picker once connected.
    @Published private(set) var pendingAfterConnect = false

    private let trtc = TRTCCloud.sharedInstance()

    override init() {
        super.init()
        trtc.addDelegate(self)
    }

    func start(_ quality: ScreenQuality) {
        self.quality = quality
        isStarting = true
        trtc.startScreenCapture(byReplaykit: TRTCVideoStreamType(rawValue: 2) ?? .sub,
                                encParam: quality.encParam,
                                appGroup: Self.appGroup)
        BroadcastPicker.show()
        DispatchQueue.main.asyncAfter(deadline: .now() + 20) { [weak self] in
            if self?.isSharing == false { self?.isStarting = false }
        }
    }

    /// The round "الشاشة" button in the call screen.
    func tapShare(callActive: Bool) {
        if isSharing || isStarting { stop(); return }
        if callActive { showPicker = true } else { pendingAfterConnect.toggle() }
    }

    /// From the chat menu: start the call, then offer screen sharing when it connects.
    func requestAfterConnect() { pendingAfterConnect = true }

    func callBecameActive() {
        guard pendingAfterConnect else { return }
        pendingAfterConnect = false
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.6) { [weak self] in self?.showPicker = true }
    }

    func stop() {
        trtc.stopScreenCapture()
        isSharing = false
        isStarting = false
    }

    /// Called when a call ends.
    func reset() {
        if isSharing || isStarting { trtc.stopScreenCapture() }
        isSharing = false
        isStarting = false
        remoteSharer = nil
        pendingAfterConnect = false
        showPicker = false
    }
}

extension ScreenShareManager: TRTCCloudDelegate {
    func onScreenCaptureStarted() {
        isStarting = false
        isSharing = true
    }

    func onScreenCaptureStoped(_ reason: Int32) {
        isSharing = false
        isStarting = false
    }

    func onUserSubStreamAvailable(_ userId: String, available: Bool) {
        if available {
            remoteSharer = userId
        } else if remoteSharer == userId {
            remoteSharer = nil
        }
    }

    func onRemoteUserLeaveRoom(_ userId: String, reason: Int) {
        if remoteSharer == userId { remoteSharer = nil }
    }

    func onExitRoom(_ reason: Int) {
        reset()
    }
}

/// Opens the system "Start Broadcast" sheet pointed at our extension.
enum BroadcastPicker {
    static func show() {
        let picker = RPSystemBroadcastPickerView(frame: CGRect(x: 0, y: 0, width: 60, height: 60))
        picker.showsMicrophoneButton = false
        if let plugins = Bundle.main.builtInPlugInsURL,
           let urls = try? FileManager.default.contentsOfDirectory(at: plugins, includingPropertiesForKeys: nil),
           let appex = urls.first(where: { $0.pathExtension == "appex" }),
           let id = Bundle(url: appex)?.bundleIdentifier {
            picker.preferredExtension = id   // Sideloadly may rename bundle IDs, so read it at runtime
        }
        for case let button as UIButton in picker.subviews {
            button.sendActions(for: .allTouchEvents)
        }
    }
}

/// Renders a remote user's shared screen.
struct RemoteScreenView: UIViewRepresentable {
    let userID: String

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .black
        let trtc = TRTCCloud.sharedInstance()
        let sub = TRTCVideoStreamType(rawValue: 2) ?? .sub
        trtc.startRemoteView(userID, streamType: sub, view: view)
        let params = TRTCRenderParams()
        params.fillMode = TRTCVideoFillMode(rawValue: 1) ?? params.fillMode   // fit
        trtc.setRemoteRenderParams(userID, streamType: sub, params: params)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {}

    static func dismantleUIView(_ view: UIView, coordinator: ()) {
        // The stream is stopped when the sharer stops or the call ends.
    }
}

struct ScreenQualitySheet: View {
    @Environment(\.dismiss) private var dismiss
    @State private var selected: ScreenQuality = .hd
    let onStart: (ScreenQuality) -> Void

    var body: some View {
        NavigationView {
            List {
                Section(footer: Text("الشاشة تنرسل داخل المكالمة المشفّرة. بعد ما تضغط \"ابدأ\" يطلع لك iOS نافذة \"Start Broadcast\" — اضغطها.")) {
                    ForEach(ScreenQuality.allCases) { q in
                        Button { selected = q } label: {
                            HStack(spacing: 14) {
                                Image(systemName: q.icon)
                                    .font(.title3)
                                    .foregroundColor(Theme.green)
                                    .frame(width: 30)
                                VStack(alignment: .leading, spacing: 3) {
                                    Text(q.title).foregroundColor(.primary).font(.body.weight(.semibold))
                                    Text(q.detail).font(.caption).foregroundColor(.secondary)
                                }
                                Spacer()
                                Image(systemName: selected == q ? "checkmark.circle.fill" : "circle")
                                    .foregroundColor(selected == q ? Theme.green : .secondary)
                                    .font(.title3)
                            }
                            .padding(.vertical, 4)
                        }
                    }
                }
                Section {
                    Button {
                        onStart(selected)
                        dismiss()
                    } label: {
                        Label("ابدأ مشاركة الشاشة", systemImage: "rectangle.on.rectangle")
                    }
                    .buttonStyle(PrimaryButtonStyle())
                    .listRowBackground(Color.clear)
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("جودة المشاركة")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("إلغاء") { dismiss() } }
            }
        }
    }
}

/// The shared screen inside a call, tap to go full screen.
struct SharedScreenCard: View {
    let userID: String
    let name: String
    @State private var fullScreen = false

    var body: some View {
        VStack(spacing: 6) {
            RemoteScreenView(userID: userID)
                .id("\(userID)-\(fullScreen)")   // re-attach the stream after closing full screen
                .aspectRatio(9 / 16, contentMode: .fit)
                .frame(maxHeight: 340)
                .clipShape(RoundedRectangle(cornerRadius: 16, style: .continuous))
                .overlay(alignment: .topTrailing) {
                    Button { fullScreen = true } label: {
                        Image(systemName: "arrow.up.left.and.arrow.down.right")
                            .font(.system(size: 14, weight: .bold))
                            .padding(8)
                            .background(Circle().fill(Color.black.opacity(0.5)))
                    }
                    .padding(8)
                }
            Label("\(name) يشارك شاشته", systemImage: "rectangle.on.rectangle")
                .font(.caption.weight(.semibold))
        }
        .foregroundColor(.white)
        .fullScreenCover(isPresented: $fullScreen) {
            ZStack(alignment: .topLeading) {
                Color.black.ignoresSafeArea()
                RemoteScreenView(userID: userID).ignoresSafeArea()
                Button { fullScreen = false } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 18, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 40, height: 40)
                        .background(Circle().fill(Color.white.opacity(0.2)))
                }
                .padding()
            }
        }
    }
}

/// Status pill shown in both call screens.
struct ScreenShareControl: View {
    @EnvironmentObject var screen: ScreenShareManager

    var body: some View {
        Group {
            if screen.isSharing {
                Button { screen.stop() } label: {
                    Label("أنت تشارك شاشتك · \(screen.quality.title) — اضغط للإيقاف", systemImage: "record.circle")
                        .font(.footnote.weight(.semibold))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(Capsule().fill(Color.red.opacity(0.85)))
                }
            } else if screen.isStarting {
                Label("اضغط Start Broadcast عشان تبدأ المشاركة", systemImage: "hand.tap.fill")
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Color.white.opacity(0.15)))
            } else if screen.pendingAfterConnect {
                Label("مشاركة الشاشة بتبدأ أول ما يرد", systemImage: "rectangle.on.rectangle")
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .background(Capsule().fill(Color.white.opacity(0.15)))
            }
        }
        .foregroundColor(.white)
        .animation(.spring(), value: screen.isSharing)
    }
}

/// Attaches the quality sheet + auto-open on connect to a call screen.
struct ScreenSharePresenter: ViewModifier {
    @ObservedObject var screen: ScreenShareManager
    let isActive: Bool

    func body(content: Content) -> some View {
        content
            .sheet(isPresented: $screen.showPicker) {
                ScreenQualitySheet { quality in
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { screen.start(quality) }
                }
            }
            .onChange(of: isActive) { active in
                if active { screen.callBecameActive() }
            }
            .onAppear {
                if isActive { screen.callBecameActive() }
            }
    }
}
