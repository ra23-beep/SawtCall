import Foundation
import ImSDK_Plus
import UIKit

struct ChatMessage: Identifiable, Equatable {
    enum Status { case sending, sent, failed }

    let id: String
    let sender: String
    let isSelf: Bool
    let date: Date
    var body: ChatBody
    var status: Status
    var meta: ChatMeta?

    /// When a disappearing message should vanish.
    var expiry: Date? {
        guard let ttl = meta?.ttl, ttl > 0 else { return nil }
        return date.addingTimeInterval(ttl)
    }
}

/// One open conversation: history paging, live messages, replies, reactions,
/// typing indicator and disappearing messages — all end-to-end encrypted.
final class ChatViewModel: ObservableObject {
    static let timerOptions: [(String, Double)] = [("إيقاف", 0), ("ساعة", 3600), ("يوم", 86400), ("أسبوع", 604800)]

    @Published private(set) var messages: [ChatMessage] = []
    @Published private(set) var reactions: [String: [String: String]] = [:]   // msgID -> sender -> emoji
    @Published private(set) var canLoadMore = true
    @Published private(set) var isLoading = false
    @Published private(set) var typingUser: String?
    @Published private(set) var ttl: Double = 0
    @Published var replyingTo: ChatMessage?
    @Published var notice: String?

    let target: ChatTarget
    private let service: ChatService
    private let members: () -> [String]
    private var raws: [String: V2TIMMessage] = [:]
    private var oldest: V2TIMMessage?
    private var finished: [String: Bool] = [:]
    private var observer: NSObjectProtocol?
    private var typingWork: DispatchWorkItem?
    private var lastTypingSent = Date.distantPast
    private var purgeTimer: Timer?

    private var ttlKey: String { "ttl.\(service.myID).\(target.conversationID)" }

    init(target: ChatTarget, service: ChatService, members: @escaping () -> [String]) {
        self.target = target
        self.service = service
        self.members = members
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        purgeTimer?.invalidate()
    }

    func start() {
        guard observer == nil else { return }
        ttl = UserDefaults.standard.double(forKey: ttlKey)
        observer = NotificationCenter.default.addObserver(forName: .sawtNewMessage, object: nil, queue: .main) { [weak self] note in
            guard let self, let msg = note.object as? V2TIMMessage, self.belongs(msg) else { return }
            self.insert([msg], atEnd: true)
            self.service.markRead(self.target)
        }
        purgeTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.purgeExpired() }
        let ids = target.isGroup ? members() : [target.id]
        service.ensureKeys(for: ids, force: true) {}
        loadMore()
        service.markRead(target)
    }

    func raw(_ id: String) -> V2TIMMessage? { raws[id] }

    private func belongs(_ msg: V2TIMMessage) -> Bool {
        if target.isGroup { return msg.groupID == target.id }
        return (msg.groupID ?? "").isEmpty && msg.userID == target.id
    }

    func loadMore() {
        guard canLoadMore, !isLoading else { return }
        isLoading = true
        let handle: ([V2TIMMessage]?) -> Void = { [weak self] list in
            guard let self else { return }
            let msgs = list ?? []
            self.isLoading = false
            self.canLoadMore = msgs.count == 20
            if let last = msgs.last { self.oldest = last }
            self.insert(msgs.reversed(), atEnd: false)
        }
        let fail: V2TIMFail = { [weak self] _, _ in self?.isLoading = false }
        let im = V2TIMManager.sharedInstance()!
        if target.isGroup {
            im.getGroupHistoryMessageList(groupID: target.id, count: 20, lastMsg: oldest, succ: handle, fail: fail)
        } else {
            im.getC2CHistoryMessageList(userID: target.id, count: 20, lastMsg: oldest, succ: handle, fail: fail)
        }
    }

    private func insert(_ msgs: [V2TIMMessage], atEnd: Bool) {
        var fresh: [ChatMessage] = []
        for msg in msgs {
            guard let id = msg.msgID, raws[id] == nil else { continue }
            raws[id] = msg
            let status: ChatMessage.Status = msg.status.rawValue == 3 ? .failed : .sent
            let item = ChatMessage(
                id: id,
                sender: msg.sender ?? "",
                isSelf: msg.isSelf,
                date: msg.timestamp ?? Date(),
                body: service.cachedBody(id) ?? .pending,
                status: status,
                meta: service.meta(id)
            )
            if let body = service.cachedBody(id) {
                if apply(body, from: item, live: atEnd) { fresh.append(item) }
            } else {
                fresh.append(item)
                service.decode(msg) { [weak self] body in self?.decoded(id, body, live: atEnd) }
            }
        }
        if atEnd { messages.append(contentsOf: fresh) } else { messages.insert(contentsOf: fresh, at: 0) }
        purgeExpired()
    }

    private func decoded(_ id: String, _ body: ChatBody, live: Bool) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        var item = messages[index]
        item.body = body
        item.meta = service.meta(id)
        if apply(body, from: item, live: live) {
            messages[index] = item
        } else {
            messages.remove(at: index)
        }
        purgeExpired()
    }

    /// Handles control messages. Returns true when the message should be shown as a bubble.
    private func apply(_ body: ChatBody, from item: ChatMessage, live: Bool) -> Bool {
        switch body {
        case .reaction(let targetID, let emoji):
            var forMessage = reactions[targetID] ?? [:]
            forMessage[item.sender] = emoji.isEmpty ? nil : emoji
            reactions[targetID] = forMessage
            return false
        case .typing:
            if live, !item.isSelf { showTyping(item.sender) }
            return false
        case .timer(let seconds):
            // The newest timer message wins.
            if live || messages.allSatisfy({ if case .timer = $0.body { return false }; return true }) {
                setLocalTTL(seconds)
            }
            if !item.isSelf, live { typingUser = nil }
            return true
        default:
            if live, item.sender == typingUser { typingUser = nil }
            return true
        }
    }

    private func update(_ id: String, _ change: (inout ChatMessage) -> Void) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        change(&messages[index])
    }

    // MARK: - Typing

    private func showTyping(_ user: String) {
        typingUser = user
        typingWork?.cancel()
        let work = DispatchWorkItem { [weak self] in self?.typingUser = nil }
        typingWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 4, execute: work)
    }

    /// Called as the user types; sends at most one encrypted online-only ping every 3s.
    func userIsTyping() {
        guard Date().timeIntervalSince(lastTypingSent) > 3 else { return }
        lastTypingSent = Date()
        let ids = target.isGroup ? members() : [target.id]
        service.send(ChatContent(t: "typing"), to: target, members: ids, onlineOnly: true) { _, _, _ in }
    }

    // MARK: - Disappearing messages

    private func setLocalTTL(_ seconds: Double) {
        ttl = seconds
        UserDefaults.standard.set(seconds, forKey: ttlKey)
    }

    func setTimer(_ seconds: Double) {
        guard seconds != ttl else { return }
        setLocalTTL(seconds)
        send(ChatContent(t: "timer", d: seconds), attachment: nil)
    }

    private func purgeExpired() {
        let now = Date()
        let expired = messages.filter { ($0.expiry ?? .distantFuture) <= now }
        guard !expired.isEmpty else { return }
        let ids = Set(expired.map(\.id))
        messages.removeAll { ids.contains($0.id) }
        service.deleteLocally(ids.compactMap { raws[$0] })
    }

    // MARK: - Actions

    func react(_ emoji: String, to message: ChatMessage) {
        let current = reactions[message.id]?[service.myID]
        let value = current == emoji ? "" : emoji   // tapping the same emoji removes it
        var forMessage = reactions[message.id] ?? [:]
        forMessage[service.myID] = value.isEmpty ? nil : value
        reactions[message.id] = forMessage
        send(ChatContent(t: "react", e: value, tg: message.id), attachment: nil, visible: false)
    }

    func deleteForMe(_ message: ChatMessage) {
        messages.removeAll { $0.id == message.id }
        if let raw = raws[message.id] { service.deleteLocally([raw]) }
    }

    func sendText(_ raw: String) {
        let text = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return }
        send(ChatContent(t: "text", text: text), attachment: nil)
    }

    func sendImage(_ image: UIImage) {
        let resized = image.resizedForChat()
        guard let jpeg = resized.jpegData(compressionQuality: 0.8),
              let sealed = try? MessageCrypto.sealFile(jpeg)
        else { notice = "تعذّر تجهيز الصورة"; return }
        let content = ChatContent(t: "image", fk: sealed.key, w: Double(resized.size.width), h: Double(resized.size.height))
        send(content, attachment: sealed.blob)
    }

    func sendVoice(_ audio: Data, duration: TimeInterval) {
        guard let sealed = try? MessageCrypto.sealFile(audio) else { notice = "تعذّر تجهيز الرسالة الصوتية"; return }
        let content = ChatContent(t: "voice", fk: sealed.key, d: duration)
        send(content, attachment: sealed.blob)
    }

    private func send(_ original: ChatContent, attachment: Data?, visible: Bool = true) {
        var content = original
        if visible, content.t != "timer" {
            if ttl > 0 { content.x = ttl }
            if let reply = replyingTo {
                content.r = reply.id
                content.rs = String(ChatService.previewText(reply.body).prefix(80))
                content.rn = reply.sender
                replyingTo = nil
            }
        }

        let ids = target.isGroup ? members() : [target.id]
        service.ensureKeys(for: ids) { [weak self] in
            guard let self else { return }
            let missing = self.service.missingKeys(in: ids)
            if !self.target.isGroup, !missing.isEmpty {
                self.notice = "صديقك لازم يحدّث التطبيق ويفتحه مرة عشان تقدر ترسل له رسائل مشفّرة."
                return
            }
            guard let msg = self.service.send(content, attachment: attachment, to: self.target, members: ids, done: { [weak self] msg, ok, _ in
                guard let id = msg.msgID else { return }
                self?.finished[id] = ok
                self?.update(id) { $0.status = ok ? .sent : .failed }
            }) else {
                self.notice = "تعذّر تشفير الرسالة"
                return
            }
            if visible, !missing.isEmpty, content.t == "text" || content.t == "image" || content.t == "voice" {
                self.notice = "\(missing.count) من أعضاء القروب ما يقدرون يقرون الرسالة لأنهم على نسخة قديمة."
            }
            guard visible, let id = msg.msgID else { return }
            self.raws[id] = msg
            self.messages.append(ChatMessage(
                id: id, sender: self.service.myID, isSelf: true, date: Date(),
                body: self.service.cachedBody(id) ?? .pending,
                status: self.finished[id].map { $0 ? ChatMessage.Status.sent : ChatMessage.Status.failed } ?? ChatMessage.Status.sending,
                meta: self.service.meta(id)
            ))
        }
    }
}

extension UIImage {
    func resizedForChat(maxSide: CGFloat = 1600) -> UIImage {
        let longest = max(size.width, size.height)
        guard longest > maxSide else { return self }
        let scale = maxSide / longest
        let newSize = CGSize(width: size.width * scale, height: size.height * scale)
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1
        return UIGraphicsImageRenderer(size: newSize, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: newSize))
        }
    }
}
