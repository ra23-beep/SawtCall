import ImSDK_Plus
import PhotosUI
import SwiftUI

struct ChatView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var chat: ChatService
    @StateObject private var vm: ChatViewModel
    @State private var draft = ""
    @State private var showPicker = false
    @State private var showSafety = false
    @State private var showGroupInfo = false
    @State private var viewing: ViewedImage?
    @StateObject private var recorder = VoiceRecorder()
    @State private var cancelRecording = false
    @State private var micPressed = false
    @FocusState private var focused: Bool

    private let target: ChatTarget

    init(target: ChatTarget, service: ChatService, members: @escaping () -> [String]) {
        self.target = target
        _vm = StateObject(wrappedValue: ChatViewModel(target: target, service: service, members: members))
    }

    private var title: String {
        target.isGroup ? (model.groups.first { $0.id == target.id }?.name ?? "قروب") : model.displayName(for: target.id)
    }

    var body: some View {
        VStack(spacing: 0) {
            if !target.isGroup, chat.keyChanges.contains(target.id) {
                keyChangedBanner
            }
            messagesList
            inputBar
        }
        .background(ChatBackground())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 1) {
                    Text(title).font(.headline)
                    Label("مشفّرة", systemImage: "lock.fill")
                        .font(.caption2)
                        .foregroundColor(Theme.green)
                }
            }
            ToolbarItemGroup(placement: .navigationBarTrailing) {
                Button {
                    if target.isGroup {
                        if let group = model.groups.first(where: { $0.id == target.id }) { model.startGroupCall(group) }
                    } else {
                        model.call.startCall(to: target.id)
                    }
                } label: { Image(systemName: "phone.fill") }
                Button {
                    if target.isGroup { showGroupInfo = true } else { showSafety = true }
                } label: { Image(systemName: target.isGroup ? "info.circle" : "lock.shield") }
            }
        }
        .onAppear { vm.start() }
        .sheet(isPresented: $showPicker) {
            ImagePicker { image in vm.sendImage(image) }
        }
        .sheet(isPresented: $showSafety) {
            SafetyNumberView(peerID: target.id).environmentObject(model).environmentObject(chat)
        }
        .background(
            NavigationLink(destination: GroupDetailView(groupID: target.id), isActive: $showGroupInfo) { EmptyView() }
        )
        .fullScreenCover(item: $viewing) { item in
            ImageViewer(image: item.image)
        }
        .alert(vm.notice ?? "", isPresented: Binding(get: { vm.notice != nil }, set: { if !$0 { vm.notice = nil } })) {
            Button("تمام", role: .cancel) {}
        }
    }

    private var keyChangedBanner: some View {
        Button { showSafety = true } label: {
            HStack(spacing: 10) {
                Image(systemName: "exclamationmark.shield.fill")
                Text("مفتاح الأمان حق صديقك تغيّر. اضغط وتحقّق من رقم الأمان.")
                    .font(.footnote)
                    .multilineTextAlignment(.leading)
                Spacer()
            }
            .padding(12)
            .foregroundColor(.white)
            .background(Color.orange)
        }
    }

    private var messagesList: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing: 6) {
                    if vm.canLoadMore {
                        ProgressView()
                            .padding()
                            .onAppear { vm.loadMore() }
                    }
                    EncryptionNote()
                    ForEach(Array(vm.messages.enumerated()), id: \.element.id) { index, message in
                        let previous = index > 0 ? vm.messages[index - 1] : nil
                        MessageRow(
                            message: message,
                            showSender: target.isGroup && !message.isSelf && previous?.sender != message.sender,
                            senderName: model.displayName(for: message.sender),
                            raw: vm.raw(message.id),
                            onImageTap: { viewing = ViewedImage(image: $0) }
                        )
                        .id(message.id)
                        .transition(.asymmetric(
                            insertion: .scale(scale: 0.5, anchor: message.isSelf ? .bottomTrailing : .bottomLeading)
                                .combined(with: .opacity),
                            removal: .opacity
                        ))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .animation(.spring(response: 0.38, dampingFraction: 0.72), value: vm.messages.count)
            }
            .onChange(of: vm.messages.last?.id) { id in
                guard let id else { return }
                withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .bottom) }
            }
            .onTapGesture { focused = false }
        }
    }

    private var inCall: Bool { model.call.state != .idle || model.groupCall.state != .idle }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 10) {
            if recorder.isRecording {
                RecordingBar(recorder: recorder, cancelling: cancelRecording)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                Button { showPicker = true } label: {
                    Image(systemName: "photo.fill.on.rectangle.fill")
                        .font(.system(size: 22))
                        .foregroundColor(Theme.green)
                        .frame(width: 38, height: 38)
                }
                TextField("رسالة مشفّرة…", text: $draft)
                    .focused($focused)
                    .padding(.horizontal, 14)
                    .padding(.vertical, 10)
                    .background(Capsule().fill(Color(.secondarySystemBackground)))
                    .submitLabel(.send)
                    .onSubmit(send)
            }

            if draft.trimmingCharacters(in: .whitespaces).isEmpty {
                micButton
            } else {
                Button(action: send) {
                    Image(systemName: "arrow.up")
                        .font(.system(size: 17, weight: .bold))
                        .foregroundColor(.white)
                        .frame(width: 38, height: 38)
                        .background(Circle().fill(Theme.gradient))
                }
                .transition(.scale.combined(with: .opacity))
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
        .animation(.spring(response: 0.3, dampingFraction: 0.7), value: draft.isEmpty)
        .animation(.spring(response: 0.3, dampingFraction: 0.8), value: recorder.isRecording)
    }

    /// Hold to record, release to send, slide up to cancel.
    private var micButton: some View {
        Image(systemName: "mic.fill")
            .font(.system(size: 18, weight: .bold))
            .foregroundColor(.white)
            .frame(width: 38, height: 38)
            .background(Circle().fill(cancelRecording ? AnyShapeStyle(Color.red) : AnyShapeStyle(Theme.gradient)))
            .scaleEffect(recorder.isRecording ? 1.6 : 1)
            .offset(y: recorder.isRecording && cancelRecording ? -20 : 0)
            .opacity(inCall ? 0.4 : 1)
            .gesture(
                DragGesture(minimumDistance: 0)
                    .onChanged { value in
                        guard !inCall else { return }
                        if !micPressed {
                            micPressed = true
                            cancelRecording = false
                            focused = false
                            VoicePlayer.shared.stop()
                            recorder.start()
                        }
                        cancelRecording = value.translation.height < -60
                    }
                    .onEnded { _ in
                        guard micPressed else { return }
                        micPressed = false
                        if cancelRecording {
                            recorder.cancel()
                        } else if let result = recorder.finish() {
                            vm.sendVoice(result.data, duration: result.duration)
                        }
                        cancelRecording = false
                    }
            )
            .animation(.spring(response: 0.3, dampingFraction: 0.6), value: recorder.isRecording)
            .animation(.spring(), value: cancelRecording)
            .transition(.scale.combined(with: .opacity))
    }

    private func send() {
        let text = draft
        draft = ""
        vm.sendText(text)
    }
}

private struct ViewedImage: Identifiable {
    let id = UUID()
    let image: UIImage
}

private struct EncryptionNote: View {
    var body: some View {
        Label("الرسائل والصور مشفّرة من طرف لطرف. محد يقدر يقراها غيركم، ولا حتى السيرفر.", systemImage: "lock.fill")
            .font(.caption2)
            .foregroundColor(.secondary)
            .multilineTextAlignment(.center)
            .padding(10)
            .background(RoundedRectangle(cornerRadius: 12).fill(Color.yellow.opacity(0.15)))
            .padding(.horizontal, 30)
            .padding(.vertical, 8)
    }
}

private struct ChatBackground: View {
    var body: some View {
        LinearGradient(
            colors: [Theme.green.opacity(0.06), Color(.systemBackground), Theme.deep.opacity(0.06)],
            startPoint: .top, endPoint: .bottom
        )
        .ignoresSafeArea()
    }
}

// MARK: - Message row

private struct MessageRow: View {
    @EnvironmentObject var chat: ChatService
    let message: ChatMessage
    let showSender: Bool
    let senderName: String
    let raw: V2TIMMessage?
    let onImageTap: (UIImage) -> Void

    var body: some View {
        HStack {
            if message.isSelf { Spacer(minLength: 50) }
            VStack(alignment: message.isSelf ? .trailing : .leading, spacing: 3) {
                if showSender {
                    Text(senderName)
                        .font(.caption.weight(.semibold))
                        .foregroundColor(Theme.deep)
                        .padding(.horizontal, 8)
                }
                content
                meta
            }
            if !message.isSelf { Spacer(minLength: 50) }
        }
    }

    @ViewBuilder
    private var content: some View {
        switch message.body {
        case .pending:
            bubble(Text("🔒 جاري فك التشفير…").italic().foregroundColor(.secondary))
        case .locked(let reason):
            bubble(Text(reason).font(.footnote).foregroundColor(.secondary))
        case .text(let text):
            if text.isBigEmoji {
                BigEmoji(text: text)
            } else {
                bubble(Text(text))
            }
        case .image(let key, let aspect):
            EncryptedImage(raw: raw, fileKey: key, aspect: aspect, onTap: onImageTap)
        case .voice(let key, let duration):
            VoiceBubble(id: message.id, raw: raw, fileKey: key, duration: duration, isSelf: message.isSelf)
        }
    }

    private func bubble<V: View>(_ inner: V) -> some View {
        inner
            .foregroundColor(message.isSelf ? .white : .primary)
            .padding(.horizontal, 14)
            .padding(.vertical, 9)
            .background(
                RoundedRectangle(cornerRadius: 20, style: .continuous)
                    .fill(message.isSelf ? AnyShapeStyle(Theme.gradient) : AnyShapeStyle(Color(.secondarySystemBackground)))
            )
    }

    private var meta: some View {
        HStack(spacing: 4) {
            Text(message.date, style: .time)
            if message.isSelf {
                switch message.status {
                case .sending: Image(systemName: "clock")
                case .sent: Image(systemName: "checkmark")
                case .failed: Image(systemName: "exclamationmark.circle.fill").foregroundColor(.red)
                }
            }
        }
        .font(.system(size: 10))
        .foregroundColor(.secondary)
        .padding(.horizontal, 6)
    }
}

private struct BigEmoji: View {
    let text: String
    @State private var popped = false

    var body: some View {
        Text(text)
            .font(.system(size: 64))
            .scaleEffect(popped ? 1 : 0.3)
            .rotationEffect(.degrees(popped ? 0 : -25))
            .onAppear {
                withAnimation(.spring(response: 0.5, dampingFraction: 0.45)) { popped = true }
            }
    }
}

private struct EncryptedImage: View {
    @EnvironmentObject var chat: ChatService
    let raw: V2TIMMessage?
    let fileKey: String
    let aspect: Double
    let onTap: (UIImage) -> Void
    @State private var image: UIImage?
    @State private var failed = false

    var body: some View {
        let width: CGFloat = 230
        let height = min(max(width / CGFloat(max(aspect, 0.1)), 120), 320)
        ZStack {
            if let image {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
                    .transition(.opacity)
                    .onTapGesture { onTap(image) }
            } else {
                RoundedRectangle(cornerRadius: 18).fill(Color(.secondarySystemBackground))
                if failed {
                    Label("ما قدرنا نفتح الصورة", systemImage: "photo").font(.caption).foregroundColor(.secondary)
                } else {
                    VStack(spacing: 6) {
                        ProgressView()
                        Text("🔒 فك تشفير الصورة").font(.caption2).foregroundColor(.secondary)
                    }
                }
            }
        }
        .frame(width: width, height: height)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .onAppear(perform: load)
    }

    private func load() {
        guard image == nil, let raw else { return }
        chat.image(for: raw, fileKey: fileKey) { result in
            DispatchQueue.main.async {
                withAnimation(.easeIn(duration: 0.25)) {
                    if let result { image = result } else { failed = true }
                }
            }
        }
    }
}

struct ImageViewer: View {
    let image: UIImage
    @Environment(\.dismiss) private var dismiss
    @State private var scale: CGFloat = 1

    var body: some View {
        ZStack(alignment: .topLeading) {
            Color.black.ignoresSafeArea()
            Image(uiImage: image)
                .resizable()
                .scaledToFit()
                .scaleEffect(scale)
                .gesture(MagnificationGesture()
                    .onChanged { scale = max(1, $0) }
                    .onEnded { _ in withAnimation(.spring()) { scale = 1 } })
                .frame(maxWidth: .infinity, maxHeight: .infinity)
            Button { dismiss() } label: {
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

struct ImagePicker: UIViewControllerRepresentable {
    let onPick: (UIImage) -> Void

    func makeUIViewController(context: Context) -> PHPickerViewController {
        var config = PHPickerConfiguration()
        config.filter = .images
        config.selectionLimit = 1
        let picker = PHPickerViewController(configuration: config)
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: PHPickerViewController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(onPick: onPick) }

    final class Coordinator: NSObject, PHPickerViewControllerDelegate {
        let onPick: (UIImage) -> Void
        init(onPick: @escaping (UIImage) -> Void) { self.onPick = onPick }

        func picker(_ picker: PHPickerViewController, didFinishPicking results: [PHPickerResult]) {
            picker.dismiss(animated: true)
            guard let provider = results.first?.itemProvider, provider.canLoadObject(ofClass: UIImage.self) else { return }
            provider.loadObject(ofClass: UIImage.self) { object, _ in
                guard let image = object as? UIImage else { return }
                DispatchQueue.main.async { self.onPick(image) }
            }
        }
    }
}

extension String {
    /// 1–3 emoji and nothing else → shown big with a bounce.
    var isBigEmoji: Bool {
        let trimmed = trimmingCharacters(in: .whitespaces)
        guard !trimmed.isEmpty, trimmed.count <= 3 else { return false }
        return trimmed.allSatisfy { ch in
            ch.unicodeScalars.contains { $0.properties.isEmojiPresentation || ($0.properties.isEmoji && $0.value > 0x238C) }
        }
    }
}
