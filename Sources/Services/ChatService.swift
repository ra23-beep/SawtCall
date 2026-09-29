import Foundation
import ImSDK_Plus
import UIKit

struct ChatTarget: Hashable, Identifiable {
    let isGroup: Bool
    let id: String

    var conversationID: String { isGroup ? "group_\(id)" : "c2c_\(id)" }
}

/// What travels inside the encrypted envelope.
struct ChatContent: Codable {
    var t: String            // "text" | "image" | "voice" | "react" | "typing" | "timer"
    var text: String?
    var fk: String?          // attachment file key
    var w: Double?
    var h: Double?
    var d: Double?           // voice duration / timer seconds
    var r: String?           // reply: quoted message ID
    var rs: String?          // reply: quoted snippet
    var rn: String?          // reply: quoted sender
    var x: Double?           // disappearing: seconds until the message vanishes
    var e: String?           // reaction emoji ("" removes)
    var tg: String?          // reaction target message ID
    var th: String?          // video thumbnail (tiny JPEG, base64)
}

/// Per-message extras that ride along with the content.
struct ChatMeta: Equatable {
    var replyID: String?
    var replySnippet: String?
    var replySender: String?
    var ttl: Double?

    init(_ content: ChatContent) {
        replyID = content.r
        replySnippet = content.rs
        replySender = content.rn
        ttl = content.x
    }
}

enum ChatBody: Equatable {
    case pending
    case text(String)
    case image(fileKey: String, aspect: Double)
    case voice(fileKey: String, duration: Double)
    case video(fileKey: String, aspect: Double, duration: Double, thumbnail: String?)
    case locked(String)
    case reaction(target: String, emoji: String)
    case typing
    case timer(Double)
    case keyExchange

    init(_ content: ChatContent) {
        switch content.t {
        case "image": self = .image(fileKey: content.fk ?? "", aspect: (content.w ?? 1) / max(content.h ?? 1, 1))
        case "voice": self = .voice(fileKey: content.fk ?? "", duration: content.d ?? 0)
        case "video": self = .video(fileKey: content.fk ?? "", aspect: (content.w ?? 16) / max(content.h ?? 9, 1),
                                    duration: content.d ?? 0, thumbnail: content.th)
        case "react": self = .reaction(target: content.tg ?? "", emoji: content.e ?? "")
        case "typing": self = .typing
        case "timer": self = .timer(content.d ?? 0)
        default: self = .text(content.text ?? "")
        }
    }

    /// Control messages update state but never show as bubbles.
    var isHidden: Bool {
        switch self {
        case .reaction, .typing, .keyExchange: return true
        default: return false
        }
    }
}

struct ConversationItem: Identifiable {
    let id: String
    let target: ChatTarget
    let title: String
    let unread: Int
    let date: Date?
    let lastMessageID: String?
}

extension Notification.Name {
    static let sawtNewMessage = Notification.Name("sawtNewMessage")
    static let sawtKeyUpdated = Notification.Name("sawtKeyUpdated")
}

/// Encrypted chat on top of Tencent Chat: text goes in custom messages, images as encrypted files.
/// Tencent only ever stores ciphertext.
final class ChatService: NSObject, ObservableObject {
    @Published private(set) var conversations: [ConversationItem] = []
    @Published private(set) var previews: [String: String] = [:]   // msgID -> preview text
    @Published private(set) var totalUnread = 0
    @Published private(set) var keyChanges: Set<String> = []

    let keys = KeyDirectory()
    private var decoded: [String: ChatBody] = [:]
    private var metas: [String: ChatMeta] = [:]
    private var lastAnnounce: [String: Date] = [:]
    private let imageCache = NSCache<NSString, UIImage>()

    private var im: V2TIMManager { V2TIMManager.sharedInstance() }
    private var priority: V2TIMMessagePriority { V2TIMMessagePriority(rawValue: 0)! }

    var myID: String { keys.myID }

    func configure(userID: String) {
        keys.load(for: userID)
        decoded = [:]
        previews = [:]
        conversations = []
        keyChanges = []
        publishMyKey()
    }

    func publishMyKey() {
        let info = V2TIMUserFullInfo()
        info.selfSignature = keys.myPublicString
        im.setSelfInfo(info: info, succ: nil, fail: nil)
    }

    // MARK: - Keys

    /// Fetches identity keys we don't have yet (or refreshes them when `force`).
    func ensureKeys(for ids: [String], force: Bool = false, completion: @escaping () -> Void) {
        let wanted = Array(Set(ids.filter { $0 != myID && (force || !keys.hasFreshKey($0)) }))
        guard !wanted.isEmpty else { completion(); return }
        im.getUsersInfo(wanted, succ: { [weak self] infos in
            guard let self else { return }
            for info in infos ?? [] {
                guard let id = info.userID else { continue }
                self.keys.record(signature: info.selfSignature, for: id)
            }
            self.keyChanges = self.keys.changed
            completion()
        }, fail: { _, _ in completion() })
    }

    func acknowledgeKeyChange(_ id: String) {
        keys.acknowledgeChange(id)
        keyChanges = keys.changed
    }

    // MARK: - Decoding

    func meta(_ msgID: String) -> ChatMeta? { metas[msgID] }

    func deleteLocally(_ msgs: [V2TIMMessage]) {
        guard !msgs.isEmpty else { return }
        im.deleteMessages(msgList: msgs, succ: { [weak self] in self?.refreshConversations() }, fail: nil)
    }

    func cachedBody(_ msgID: String?) -> ChatBody? {
        guard let msgID else { return nil }
        return decoded[msgID]
    }

    func decode(_ msg: V2TIMMessage, completion: @escaping (ChatBody) -> Void) {
        if let id = msg.msgID, let cached = decoded[id] { completion(cached); return }
        let sender = msg.sender ?? ""

        let envelopeData: Data?
        switch msg.elemType.rawValue {
        case 2: envelopeData = msg.customElem?.data          // V2TIM_ELEM_TYPE_CUSTOM
        case 6: envelopeData = msg.cloudCustomData          // V2TIM_ELEM_TYPE_FILE
        default: envelopeData = nil
        }
        guard let data = envelopeData else {
            finish(msg, .locked("رسالة غير مدعومة"), completion)
            return
        }

        // Key bootstrap message.
        if let announce = try? JSONDecoder().decode(KeyAnnounce.self, from: data), announce.sawtkey == 1 {
            if !msg.isSelf {
                if keys.record(publicKey: announce.pk, for: sender) { keyUpdated(sender) }
                if announce.req == true, isRecent(msg) { announceKey(to: sender, request: false) }
            }
            finish(msg, .keyExchange, completion)
            return
        }

        guard let env = try? JSONDecoder().decode(Envelope.self, from: data) else {
            finish(msg, .locked("رسالة غير مدعومة"), completion)
            return
        }
        guard env.s == sender else {
            finish(msg, .locked("مرسل غير موثوق"), completion)
            return
        }
        // The sender's key travels with the message, so a stale profile never blocks decryption.
        if !msg.isSelf, keys.record(publicKey: env.spk, for: sender) { keyUpdated(sender) }

        let open = { [weak self] in
            guard let self else { return }
            guard let senderKey = self.keys.key(for: env.s) else {
                self.finish(msg, .locked("🔑 ما وصل مفتاح المرسل للحين"), completion)
                if !msg.isSelf { self.announceKey(to: sender, request: true) }
                return
            }
            do {
                let plain = try MessageCrypto.open(env, myID: self.myID, myKey: self.keys.myKey, senderKey: senderKey)
                let content = try JSONDecoder().decode(ChatContent.self, from: plain)
                if let id = msg.msgID { self.metas[id] = ChatMeta(content) }
                self.finish(msg, ChatBody(content), completion)
            } catch {
                // Sent to an old key of mine (e.g. after reinstalling): give the sender my current key.
                if !msg.isSelf, self.isRecent(msg) { self.announceKey(to: sender, request: false) }
                self.finish(msg, .locked(msg.isSelf
                    ? "🔒 انرسلت من نسخة قديمة للتطبيق"
                    : "🔒 انرسلت بمفتاح قديم. أرسلنا مفتاحك الجديد، الرسايل الجاية بتوصل عادي."), completion)
            }
        }
        if keys.key(for: env.s) != nil {
            open()
        } else {
            // Never leave a message hanging if the profile lookup is slow or never answers.
            var answered = false
            DispatchQueue.main.asyncAfter(deadline: .now() + 6) { [weak self] in
                guard !answered, let self, self.decoded[msg.msgID ?? ""] == nil else { return }
                completion(.locked("🔑 ما وصل مفتاح المرسل للحين"))
                if !msg.isSelf { self.announceKey(to: sender, request: true) }
            }
            ensureKeys(for: [env.s]) {
                answered = true
                open()
            }
        }
    }

    // MARK: - Key exchange

    private func isRecent(_ msg: V2TIMMessage) -> Bool {
        guard let date = msg.timestamp else { return false }
        return Date().timeIntervalSince(date) < 3 * 24 * 3600
    }

    private func keyUpdated(_ id: String) {
        keyChanges = keys.changed
        NotificationCenter.default.post(name: .sawtKeyUpdated, object: id)
    }

    /// Sends my public key to someone (optionally asking for theirs). Throttled per person.
    func announceKey(to userID: String, request: Bool) {
        guard userID != myID, !userID.isEmpty else { return }
        if let last = lastAnnounce[userID], Date().timeIntervalSince(last) < 30 { return }
        lastAnnounce[userID] = Date()
        guard let data = try? JSONEncoder().encode(KeyAnnounce(pk: keys.myPublicB64, req: request)) else { return }
        let message: V2TIMMessage = im.createCustomMessage(data: data)
        if let id = message.msgID { decoded[id] = .keyExchange; previews[id] = Self.previewText(.keyExchange) }
        im.sendMessage(message: message, receiver: userID, groupID: nil, priority: priority,
                       onlineUserOnly: false, offlinePushInfo: nil, progress: nil, succ: nil, fail: nil)
    }

    /// Always asks the server for the current member list (the cached one may be empty).
    func fetchGroupMembers(_ groupID: String, completion: @escaping ([String]) -> Void) {
        im.getGroupMemberList(groupID, filter: 0, nextSeq: 0, succ: { _, members in
            completion((members ?? []).compactMap { $0.userID })
        }, fail: { _, _ in completion([]) })
    }

    private func finish(_ msg: V2TIMMessage, _ body: ChatBody, _ completion: (ChatBody) -> Void) {
        if let id = msg.msgID {
            decoded[id] = body
            previews[id] = Self.previewText(body)
        }
        completion(body)
    }

    static func previewText(_ body: ChatBody) -> String {
        switch body {
        case .pending: return "رسالة جديدة"
        case .text(let text): return text
        case .image: return "📷 صورة"
        case .video: return "🎬 فيديو"
        case .voice(_, let duration): return "🎤 رسالة صوتية (\(TimeInterval(duration).callDuration))"
        case .locked(let reason): return reason
        case .reaction(_, let emoji): return emoji.isEmpty ? "شال تفاعله" : "تفاعل \(emoji)"
        case .typing: return "يكتب…"
        case .keyExchange: return "🔑 تبادل مفاتيح الأمان"
        case .timer(let seconds): return seconds > 0 ? "⏱ فعّل الرسائل المؤقتة" : "⏱ وقّف الرسائل المؤقتة"
        }
    }

    // MARK: - Sending

    /// Returns the created message right away (for optimistic UI); `done` reports the final result.
    @discardableResult
    func send(_ content: ChatContent, attachment: Data? = nil, to target: ChatTarget, members: [String],
              onlineOnly: Bool = false,
              done: @escaping (V2TIMMessage, Bool, String?) -> Void) -> V2TIMMessage? {
        let recipientIDs = Array(Set((target.isGroup ? members : [target.id]) + [myID]))
        var recipients: [String: IdentityPublicKey] = [:]
        for id in recipientIDs {
            if let key = keys.key(for: id) { recipients[id] = key }
        }
        if !target.isGroup, recipients[target.id] == nil { return nil }

        guard let plain = try? JSONEncoder().encode(content),
              let env = try? MessageCrypto.seal(plain, myID: myID, myKey: keys.myKey, recipients: recipients),
              let envData = try? JSONEncoder().encode(env)
        else { return nil }

        let message: V2TIMMessage
        if let attachment {
            let msgTmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString + ".enc")
            guard (try? attachment.write(to: msgTmp)) != nil else { return nil }
            message = im.createFileMessage(filePath: msgTmp.path, fileName: "sawt-\(content.t).enc")
            message.cloudCustomData = envData
            if let id = message.msgID { try? attachment.write(to: encryptedFileURL(id)) }
        } else {
            message = im.createCustomMessage(data: envData)
        }
        if let id = message.msgID, !onlineOnly {
            let body = ChatBody(content)
            decoded[id] = body
            metas[id] = ChatMeta(content)
            previews[id] = Self.previewText(body)
        }

        im.sendMessage(
            message: message,
            receiver: target.isGroup ? nil : target.id,
            groupID: target.isGroup ? target.id : nil,
            priority: priority,
            onlineUserOnly: onlineOnly,
            offlinePushInfo: nil,
            progress: nil,
            succ: { [weak self] in
                done(message, true, nil)
                if !onlineOnly { self?.refreshConversations() }
            },
            fail: { code, desc in done(message, false, "(\(code)) \(desc ?? "")") }
        )
        return message
    }

    func missingKeys(in ids: [String]) -> [String] {
        ids.filter { $0 != myID && keys.key(for: $0) == nil }
    }

    // MARK: - Images

    private func encryptedFileURL(_ msgID: String) -> URL {
        let dir = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("sawt-enc", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir.appendingPathComponent(msgID.replacingOccurrences(of: "/", with: "_") + ".enc")
    }

    /// Downloads (if needed) the encrypted image and decrypts it in memory only.
    func image(for msg: V2TIMMessage, fileKey: String, completion: @escaping (UIImage?) -> Void) {
        guard let id = msg.msgID else { completion(nil); return }
        if let cached = imageCache.object(forKey: id as NSString) { completion(cached); return }
        fileData(for: msg, fileKey: fileKey) { [weak self] data in
            guard let data, let image = UIImage(data: data) else { completion(nil); return }
            self?.imageCache.setObject(image, forKey: id as NSString)
            completion(image)
        }
    }

    /// Downloads (if needed) an encrypted attachment and decrypts it in memory only.
    /// The file on disk always stays encrypted.
    func fileData(for msg: V2TIMMessage, fileKey: String, completion: @escaping (Data?) -> Void) {
        guard let id = msg.msgID else { completion(nil); return }
        let url = encryptedFileURL(id)

        let decrypt = {
            guard let blob = try? Data(contentsOf: url),
                  let plain = try? MessageCrypto.openFile(blob, key: fileKey)
            else { completion(nil); return }
            completion(plain)
        }

        if FileManager.default.fileExists(atPath: url.path) { decrypt(); return }
        if let local = msg.fileElem?.path, FileManager.default.fileExists(atPath: local) {
            try? FileManager.default.copyItem(atPath: local, toPath: url.path)
            decrypt()
            return
        }
        guard let elem = msg.fileElem else { completion(nil); return }
        elem.downloadFile(path: url.path, progress: nil, succ: { decrypt() }, fail: { _, _ in completion(nil) })
    }

    // MARK: - Conversations

    func refreshConversations() {
        im.getConversationList(nextSeq: 0, count: 100, succ: { [weak self] list, _, _ in
            guard let self else { return }
            var items: [ConversationItem] = []
            var unread = 0
            for conv in list ?? [] {
                let isGroup = conv.type.rawValue == 2
                guard let targetID = isGroup ? conv.groupID : conv.userID, let convID = conv.conversationID else { continue }
                let last = conv.lastMessage
                items.append(ConversationItem(
                    id: convID,
                    target: ChatTarget(isGroup: isGroup, id: targetID),
                    title: conv.showName ?? targetID,
                    unread: Int(conv.unreadCount),
                    date: last?.timestamp,
                    lastMessageID: last?.msgID
                ))
                unread += Int(conv.unreadCount)
                if let last { self.decode(last) { _ in } }
            }
            self.conversations = items
            self.totalUnread = unread
        }, fail: { _, _ in })
    }

    func markRead(_ target: ChatTarget) {
        im.cleanConversationUnreadMessageCount(
            conversationID: target.conversationID, cleanTimestamp: 0, cleanSequence: 0,
            succ: { [weak self] in self?.refreshConversations() }, fail: nil)
    }

    func deleteConversation(_ item: ConversationItem) {
        im.deleteConversation(conversation: item.id, succ: { [weak self] in
            self?.refreshConversations()
        }, fail: nil)
    }
}

extension ChatService: V2TIMAdvancedMsgListener {
    func onRecvNewMessage(msg: V2TIMMessage?) {
        guard let msg else { return }
        NotificationCenter.default.post(name: .sawtNewMessage, object: msg)
        refreshConversations()
    }
}

