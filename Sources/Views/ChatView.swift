import ImSDK_Plus
import PhotosUI
import SwiftUI

struct ChatView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var chat: ChatService
    @StateObject private var vm: ChatViewModel
    @State private var draft = ""
    @State private var showPicker = false
    @State private var showCamera = false
    @State private var showSafety = false
    @State private var showGroupInfo = false
    @State private var viewing: ViewedImage?
    @StateObject private var recorder = VoiceRecorder()
    @State private var cancelRecording = false
    @State private var micPressed = false
    @State private var retryPrompt: ChatMessage?
    @FocusState private var focused: Bool

    private let target: ChatTarget

    init(target: ChatTarget, service: ChatService, members: @escaping () -> [String]) {
        self.target = target
        _vm = StateObject(wrappedValue: ChatViewModel(target: target, service: service, members: members))
    }

    private var title: String {
        target.isGroup ? (model.groups.first { $0.id == target.id }?.name ?? "قروب") : model.displayName(for: target.id)
    }

    private var subtitle: String {
        if let user = vm.typingUser {
            return target.isGroup ? "\(model.displayName(for: user)) يكتب…" : "يكتب…"
        }
        if vm.ttl > 0, let option = ChatViewModel.timerOptions.first(where: { $0.1 == vm.ttl }) {
            return "مشفّرة · تختفي بعد \(option.0)"
        }
        return "مشفّرة"
    }

    var body: some View {
        VStack(spacing: 0) {
            if !target.isGroup, chat.keyChanges.contains(target.id) {
                keyChangedBanner
            }
            messagesList
            if vm.preparingVideo {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("🎬 نضغط الفيديو ونشفّره…")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(8)
                .frame(maxWidth: .infinity)
                .background(.ultraThinMaterial)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if vm.waitingForKeys {
                HStack(spacing: 8) {
                    ProgressView()
                    Text("🔑 نبادل مفاتيح التشفير مع صديقك… الرسالة بتنرسل تلقائياً")
                        .font(.caption)
                        .foregroundColor(.secondary)
                }
                .padding(8)
                .frame(maxWidth: .infinity)
                .background(.ultraThinMaterial)
                .transition(.move(edge: .bottom).combined(with: .opacity))
            }
            if let reply = vm.replyingTo { replyBar(reply) }
            inputBar
        }
        .background(ChatBackground())
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .principal) {
                VStack(spacing: 1) {
                    Text(title).font(.headline)
                    Label(subtitle, systemImage: vm.typingUser != nil ? "ellipsis.bubble.fill" : (vm.ttl > 0 ? "timer" : "lock.fill"))
                        .font(.caption2)
                        .foregroundColor(Theme.green)
                        .animation(.easeInOut, value: subtitle)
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
                Menu {
                    Button {
                        model.screen.requestAfterConnect()
                        if target.isGroup {
                            if let group = model.groups.first(where: { $0.id == target.id }) { model.startGroupCall(group) }
                        } else {
                            model.call.startCall(to: target.id)
                        }
                    } label: {
                        Label("مشاركة الشاشة", systemImage: "rectangle.on.rectangle")
                    }
                    Section("الرسائل المؤقتة") {
                        ForEach(ChatViewModel.timerOptions, id: \.1) { option in
                            Button {
                                vm.setTimer(option.1)
                            } label: {
                                if vm.ttl == option.1 { Label(option.0, systemImage: "checkmark") } else { Text(option.0) }
                            }
                        }
                    }
                    Button {
                        if target.isGroup { showGroupInfo = true } else { showSafety = true }
                    } label: {
                        Label(target.isGroup ? "معلومات القروب" : "رقم الأمان",
                              systemImage: target.isGroup ? "info.circle" : "lock.shield")
                    }
                } label: { Image(systemName: "ellipsis.circle") }
            }
        }
        .onAppear { vm.start() }
        .onChange(of: draft) { text in
            if !text.isEmpty { vm.userIsTyping() }
        }
        .sheet(isPresented: $showPicker) {
            MediaPicker { picked in
                switch picked {
                case .image(let image): vm.sendImage(image)
                case .video(let url): vm.sendVideo(url)
                }
            }
        }
        .fullScreenCover(isPresented: $showCamera) {
            CameraPicker { image in vm.sendImage(image) }.ignoresSafeArea()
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
        .confirmationDialog(
            "ما انرسلت الرسالة" + (retryPrompt.flatMap { vm.failures[$0.id] }.map { $0.isEmpty ? "" : "\n\($0)" } ?? ""),
            isPresented: Binding(get: { retryPrompt != nil }, set: { if !$0 { retryPrompt = nil } }),
            titleVisibility: .visible
        ) {
            Button("إعادة الإرسال") {
                if let message = retryPrompt { vm.retry(message) }
                retryPrompt = nil
            }
            Button("حذف", role: .destructive) {
                if let message = retryPrompt { vm.deleteForMe(message) }
                retryPrompt = nil
            }
        }
        .animation(.easeInOut, value: vm.waitingForKeys)
        .animation(.easeInOut, value: vm.preparingVideo)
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
                        row(message, previous: previous)
                            .id(message.id)
                            .transition(.asymmetric(
                                insertion: .scale(scale: 0.5, anchor: message.isSelf ? .bottomTrailing : .bottomLeading)
                                    .combined(with: .opacity),
                                removal: .scale(scale: 0.8).combined(with: .opacity)
                            ))
                    }
                    if vm.typingUser != nil {
                        TypingBubble()
                            .id("typing")
                            .transition(.scale(scale: 0.5, anchor: .bottomLeading).combined(with: .opacity))
                    }
                }
                .padding(.horizontal, 10)
                .padding(.vertical, 8)
                .animation(.spring(response: 0.38, dampingFraction: 0.72), value: vm.messages.count)
                .animation(.spring(response: 0.35, dampingFraction: 0.7), value: vm.typingUser)
            }
            .onChange(of: vm.messages.last?.id) { id in
                guard let id else { return }
                withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo(id, anchor: .bottom) }
            }
            .onChange(of: vm.typingUser) { user in
                guard user != nil else { return }
                withAnimation(.easeOut(duration: 0.25)) { proxy.scrollTo("typing", anchor: .bottom) }
            }
            .onTapGesture { focused = false }
        }
    }

    @ViewBuilder
    private func row(_ message: ChatMessage, previous: ChatMessage?) -> some View {
        if case .timer(let seconds) = message.body {
            SystemRow(text: timerText(seconds, by: message))
        } else {
            MessageRow(
                message: message,
                showSender: target.isGroup && !message.isSelf && previous?.sender != message.sender,
                senderName: model.displayName(for: message.sender),
                replySenderName: message.meta?.replySender.map { $0 == chat.myID ? "أنت" : model.displayName(for: $0) },
                raw: vm.raw(message.id),
                reactions: vm.reactions[message.id] ?? [:],
                myID: chat.myID,
                onImageTap: { viewing = ViewedImage(image: $0) },
                onReply: {
                    withAnimation { vm.replyingTo = message }
                    focused = true
                },
                onReact: { vm.react($0, to: message) },
                onDelete: { vm.deleteForMe(message) },
                onRetry: { retryPrompt = message }
            )
        }
    }

    private func timerText(_ seconds: Double, by message: ChatMessage) -> String {
        let who = message.isSelf ? "أنت" : model.displayName(for: message.sender)
        guard seconds > 0, let option = ChatViewModel.timerOptions.first(where: { $0.1 == seconds }) else {
            return "⏱ \(who) وقّف الرسائل المؤقتة"
        }
        return "⏱ \(who) خلّى الرسائل تختفي بعد \(option.0)"
    }

    private func replyBar(_ reply: ChatMessage) -> some View {
        HStack(spacing: 10) {
            Capsule().fill(Theme.green).frame(width: 4, height: 34)
            VStack(alignment: .leading, spacing: 2) {
                Text(reply.isSelf ? "ترد على نفسك" : "ترد على \(model.displayName(for: reply.sender))")
                    .font(.caption.weight(.semibold))
                    .foregroundColor(Theme.green)
                Text(ChatService.previewText(reply.body))
                    .font(.caption)
                    .foregroundColor(.secondary)
                    .lineLimit(1)
            }
            Spacer()
            Button { withAnimation { vm.replyingTo = nil } } label: {
                Image(systemName: "xmark.circle.fill").foregroundColor(.secondary)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 8)
        .background(.ultraThinMaterial)
        .transition(.move(edge: .bottom).combined(with: .opacity))
    }

    private var inCall: Bool { model.call.state != .idle || model.groupCall.state != .idle }

    private var inputBar: some View {
        HStack(alignment: .bottom, spacing: 10) {
            if recorder.isRecording {
                RecordingBar(recorder: recorder, cancelling: cancelRecording)
                    .transition(.move(edge: .bottom).combined(with: .opacity))
            } else {
                Menu {
                    Button { showPicker = true } label: { Label("صور وفيديو", systemImage: "photo.on.rectangle") }
                    if UIImagePickerController.isSourceTypeAvailable(.camera) {
                        Button { showCamera = true } label: { Label("الكاميرا", systemImage: "camera") }
                    }
                } label: {
                    Image(systemName: "plus.circle.fill")
                        .font(.system(size: 26))
                        .foregroundColor(Theme.green)
                        .frame(width: 38, height: 38)
                }
                TextField("رسالة مشفّرة…", text: $draft)
                    .focused($focused)
                    .environment(\.layoutDirection, draft.isEmpty || draft.isRTLText ? .rightToLeft : .leftToRight)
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
    let replySenderName: String?
    let raw: V2TIMMessage?
    let reactions: [String: String]
    let myID: String
    let onImageTap: (UIImage) -> Void
    let onReply: () -> Void
    let onReact: (String) -> Void
    let onDelete: () -> Void
    let onRetry: () -> Void

    static let quickReactions = ["❤️", "😂", "👍", "😮", "😢", "🙏"]
    @State private var heartBurst = false

    private var copyText: String? {
        if case .text(let text) = message.body { return text }
        return nil
    }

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
                ZStack {
                    content
                        .contextMenu { menu }
                        .onTapGesture(count: 2) { doubleTapHeart() }
                    if heartBurst {
                        Text("❤️")
                            .font(.system(size: 54))
                            .transition(.scale(scale: 0.2).combined(with: .opacity))
                    }
                }
                if !reactions.isEmpty { reactionChips }
                meta
            }
            if !message.isSelf { Spacer(minLength: 50) }
        }
    }

    @ViewBuilder
    private var menu: some View {
        Section("تفاعل") {
            ForEach(Self.quickReactions, id: \.self) { emoji in
                Button { onReact(emoji) } label: {
                    Text(reactions[myID] == emoji ? "\(emoji)  ✓" : emoji)
                }
            }
        }
        Button { onReply() } label: { Label("رد", systemImage: "arrowshape.turn.up.left") }
        if let copyText {
            Button { UIPasteboard.general.string = copyText } label: { Label("نسخ", systemImage: "doc.on.doc") }
        }
        Button(role: .destructive) { onDelete() } label: { Label("حذف عندي", systemImage: "trash") }
    }

    private func doubleTapHeart() {
        UIImpactFeedbackGenerator(style: .light).impactOccurred()
        if reactions[myID] != "❤️" { onReact("❤️") }
        withAnimation(.spring(response: 0.3, dampingFraction: 0.5)) { heartBurst = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.7) {
            withAnimation(.easeOut(duration: 0.3)) { heartBurst = false }
        }
    }

    private var reactionChips: some View {
        let counts = Dictionary(grouping: Array(reactions.values), by: { $0 }).mapValues { $0.count }
        let ordered = counts.keys.sorted { (counts[$0] ?? 0) > (counts[$1] ?? 0) }
        return HStack(spacing: 4) {
            ForEach(ordered, id: \.self) { emoji in
                Button { onReact(emoji) } label: {
                    HStack(spacing: 2) {
                        Text(emoji)
                        if (counts[emoji] ?? 0) > 1 { Text("\(counts[emoji] ?? 0)").font(.caption2.bold()) }
                    }
                    .padding(.horizontal, 7)
                    .padding(.vertical, 3)
                    .background(
                        Capsule().fill(reactions[myID] == emoji ? Theme.green.opacity(0.25) : Color(.tertiarySystemBackground))
                    )
                    .overlay(Capsule().stroke(Color(.separator), lineWidth: 0.5))
                }
                .buttonStyle(.plain)
                .transition(.scale.combined(with: .opacity))
            }
        }
        .font(.system(size: 14))
        .offset(y: -8)
        .padding(.bottom, -8)
        .animation(.spring(response: 0.3, dampingFraction: 0.6), value: reactions)
    }

    @ViewBuilder
    private var content: some View {
        switch message.body {
        case .pending:
            bubble(Text("🔒 جاري فك التشفير…").italic().foregroundColor(.secondary))
        case .locked(let reason):
            bubble(Text(reason).font(.footnote).foregroundColor(.secondary))
        case .text(let text):
            if text.isBigEmoji, message.meta?.replyID == nil {
                BigEmoji(text: text)
            } else {
                bubble(
                    Text(text)
                        .multilineTextAlignment(.leading)
                        .environment(\.layoutDirection, text.isRTLText ? .rightToLeft : .leftToRight)
                )
            }
        case .image(let key, let aspect):
            VStack(alignment: .leading, spacing: 4) {
                quoteView
                EncryptedImage(raw: raw, fileKey: key, aspect: aspect, onTap: onImageTap)
            }
        case .voice(let key, let duration):
            VStack(alignment: .leading, spacing: 4) {
                quoteView
                VoiceBubble(id: message.id, raw: raw, fileKey: key, duration: duration, isSelf: message.isSelf)
            }
        case .video(let key, let aspect, let duration, let thumbnail):
            VStack(alignment: .leading, spacing: 4) {
                quoteView
                VideoBubble(id: message.id, raw: raw, fileKey: key, aspect: aspect, duration: duration, thumbnail: thumbnail)
            }
        case .reaction, .typing, .timer, .keyExchange:
            EmptyView()
        }
    }

    @ViewBuilder
    private var quoteView: some View {
        if let snippet = message.meta?.replySnippet {
            HStack(spacing: 6) {
                Capsule().fill(message.isSelf ? Color.white : Theme.green).frame(width: 3)
                VStack(alignment: .leading, spacing: 1) {
                    Text(replySenderName ?? "").font(.caption2.weight(.bold))
                    Text(snippet).font(.caption).lineLimit(2)
                }
                .opacity(0.9)
            }
            .padding(6)
            .background(RoundedRectangle(cornerRadius: 10).fill((message.isSelf ? Color.white : Theme.green).opacity(0.15)))
            .fixedSize(horizontal: false, vertical: true)
        }
    }

    private func bubble<V: View>(_ inner: V) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            quoteView
            inner
        }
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
            if message.expiry != nil { Image(systemName: "timer") }
            Text(message.date, style: .time)
            if message.isSelf {
                switch message.status {
                case .sending: Image(systemName: "clock")
                case .sent: Image(systemName: "checkmark")
                case .failed:
                    Button(action: onRetry) {
                        Label("ما انرسلت · اضغط", systemImage: "exclamationmark.circle.fill")
                            .foregroundColor(.red)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
        .font(.system(size: 10))
        .foregroundColor(.secondary)
        .padding(.horizontal, 6)
    }
}

private struct SystemRow: View {
    let text: String

    var body: some View {
        Text(text)
            .font(.caption2)
            .foregroundColor(.secondary)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .background(Capsule().fill(Color(.secondarySystemBackground)))
            .frame(maxWidth: .infinity)
            .padding(.vertical, 4)
    }
}

private struct TypingBubble: View {
    @State private var phase = false

    var body: some View {
        HStack {
            HStack(spacing: 5) {
                ForEach(0..<3) { i in
                    Circle()
                        .fill(Color.secondary)
                        .frame(width: 8, height: 8)
                        .offset(y: phase ? -4 : 3)
                        .animation(.easeInOut(duration: 0.45).repeatForever().delay(Double(i) * 0.15), value: phase)
                }
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 13)
            .background(RoundedRectangle(cornerRadius: 20, style: .continuous).fill(Color(.secondarySystemBackground)))
            Spacer()
        }
        .onAppear { phase = true }
    }
}

struct CameraPicker: UIViewControllerRepresentable {
    let onPick: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ controller: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { parent.onPick(image) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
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
