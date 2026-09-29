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
    /// Shown while we wait for a friend's encryption key before sending.
    @Published private(set) var waitingForKeys = false
    /// Shown while a video is being compressed + encrypted.
    @Published private(set) var preparingVideo = false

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
    private var keyObserver: NSObjectProtocol?
    private var groupMembers: [String] = []
    /// Sends parked until the recipient's key arrives.
    private var queued: [(ChatContent, Data?)] = []
    private var queueTimeout: DispatchWorkItem?
    /// What each of my messages contained, so a failed one can be retried.
    private var sentContents: [String: (ChatContent, Data?)] = [:]
    private(set) var failures: [String: String] = [:]

    private var ttlKey: String { "ttl.\(service.myID).\(target.conversationID)" }

    init(target: ChatTarget, service: ChatService, members: @escaping () -> [String]) {
        self.target = target
        self.service = service
        self.members = members
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
        if let keyObserver { NotificationCenter.default.removeObserver(keyObserver) }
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
        keyObserver = NotificationCenter.default.addObserver(forName: .sawtKeyUpdated, object: nil, queue: .main) { [weak self] _ in
            self?.flushQueue()
        }
        purgeTimer = Timer.scheduledTimer(withTimeInterval: 15, repeats: true) { [weak self] _ in self?.purgeExpired() }
        if target.isGroup {
            service.fetchGroupMembers(target.id) { [weak self] ids in
                guard let self else { return }
                self.groupMembers = ids
                self.service.ensureKeys(for: ids, force: true) {}
            }
        } else {
            service.ensureKeys(for: [target.id], force: true) { [weak self] in
                guard let self else { return }
                // No key known yet: ask for it right away so the first message goes out instantly.
                if !self.service.missingKeys(in: [self.target.id]).isEmpty {
                    self.service.announceKey(to: self.target.id, request: true)
                }
            }
        }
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
        var toDecode: [(String, V2TIMMessage)] = []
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
                toDecode.append((id, msg))
            }
        }
        if atEnd { messages.append(contentsOf: fresh) } else { messages.insert(contentsOf: fresh, at: 0) }
        // Decode only after the rows exist: decryption can finish instantly (key already known),
        // and a result arriving before its row was added used to leave it stuck on "decrypting".
        for (id, msg) in toDecode {
            service.decode(msg) { [weak self] body in
                DispatchQueue.main.async { self?.decoded(id, body, live: atEnd) }
            }
        }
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
        case .keyExchange:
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

    private var recipientIDs: [String] {
        guard target.isGroup else { return [target.id] }
        let fresh = groupMembers.isEmpty ? members() : groupMembers
        return fresh
    }

    func retry(_ message: ChatMessage) {
        guard let item = sentContents[message.id] else { return }
        messages.removeAll { $0.id == message.id }
        failures[message.id] = nil
        send(item.0, attachment: item.1, visible: true, alreadyPrepared: true)
    }

    private func flushQueue() {
        guard !queued.isEmpty else { return }
        let missing = service.missingKeys(in: recipientIDs)
        if !target.isGroup, !missing.isEmpty { return }
        let items = queued
        queued = []
        queueTimeout?.cancel()
        waitingForKeys = false
        for (content, attachment) in items {
            send(content, attachment: attachment, visible: true, alreadyPrepared: true)
        }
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

    func sendVideo(_ url: URL) {
        preparingVideo = true
        VideoPrep.prepare(url) { [weak self] video, error in
            guard let self else { return }
            guard let video else {
                self.preparingVideo = false
                self.notice = error ?? "تعذّر تجهيز الفيديو"
                return
            }
            DispatchQueue.global(qos: .userInitiated).async {
                let sealed = try? MessageCrypto.sealFile(video.data)
                DispatchQueue.main.async {
                    self.preparingVideo = false
                    guard let sealed else { self.notice = "تعذّر تشفير الفيديو"; return }
                    let content = ChatContent(t: "video", fk: sealed.key, w: video.width, h: video.height,
                                              d: video.duration, th: video.thumbnail)
                    self.send(content, attachment: sealed.blob)
                }
            }
        }
    }

    func sendVoice(_ audio: Data, duration: TimeInterval) {
        guard let sealed = try? MessageCrypto.sealFile(audio) else { notice = "تعذّر تجهيز الرسالة الصوتية"; return }
        let content = ChatContent(t: "voice", fk: sealed.key, d: duration)
        send(content, attachment: sealed.blob)
    }

    private func send(_ original: ChatContent, attachment: Data?, visible: Bool = true, alreadyPrepared: Bool = false) {
        var content = original
        if visible, !alreadyPrepared, content.t != "timer" {
            if ttl > 0 { content.x = ttl }
            if let reply = replyingTo {
                content.r = reply.id
                content.rs = String(ChatService.previewText(reply.body).prefix(80))
                content.rn = reply.sender
                replyingTo = nil
            }
        }

        let prepared = content
        let ids = recipientIDs
        if target.isGroup, ids.isEmpty {
            // Member list not loaded yet: fetch it, then send (otherwise only I could read it).
            service.fetchGroupMembers(target.id) { [weak self] fetched in
                guard let self else { return }
                if fetched.isEmpty {
                    self.notice = "تعذّر جلب أعضاء القروب، تأكد من النت وجرّب مرة ثانية."
                    return
                }
                self.groupMembers = fetched
                self.send(prepared, attachment: attachment, visible: visible, alreadyPrepared: true)
            }
            return
        }
        service.ensureKeys(for: ids) { [weak self] in
            guard let self else { return }
            let missing = self.service.missingKeys(in: ids)
            missing.forEach { self.service.announceKey(to: $0, request: true) }
            if !self.target.isGroup, !missing.isEmpty {
                // Park it; it goes out automatically once the friend's app answers with its key.
                guard visible else { return }
                self.queued.append((prepared, attachment))
                self.waitingForKeys = true
                self.queueTimeout?.cancel()
                let work = DispatchWorkItem { [weak self] in
                    guard let self, !self.queued.isEmpty else { return }
                    self.queued = []
                    self.waitingForKeys = false
                    self.notice = "ما قدرنا نبادل مفاتيح التشفير مع صديقك. لازم يكون عنده آخر نسخة ويفتح التطبيق، وبعدها أرسل مرة ثانية."
                }
                self.queueTimeout = work
                DispatchQueue.main.asyncAfter(deadline: .now() + 60, execute: work)
                return
            }
            guard let msg = self.service.send(prepared, attachment: attachment, to: self.target, members: ids, done: { [weak self] msg, ok, error in
                guard let id = msg.msgID else { return }
                self?.finished[id] = ok
                if !ok { self?.failures[id] = error ?? "" }
                self?.update(id) { $0.status = ok ? .sent : .failed }
            }) else {
                self.notice = "تعذّر تشفير الرسالة"
                return
            }
            if visible, !missing.isEmpty, ["text", "image", "voice", "video"].contains(prepared.t) {
                self.notice = "\(missing.count) من أعضاء القروب ما يقدرون يقرون الرسالة لأنهم على نسخة قديمة."
            }
            guard visible, let id = msg.msgID else { return }
            self.raws[id] = msg
            self.sentContents[id] = (prepared, attachment)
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
