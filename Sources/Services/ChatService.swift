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
    var t: String            // "text" | "image" | "voice"
    var text: String?
    var fk: String?          // attachment file key
    var w: Double?
    var h: Double?
    var d: Double?           // voice duration (seconds)
}

enum ChatBody: Equatable {
    case pending
    case text(String)
    case image(fileKey: String, aspect: Double)
    case voice(fileKey: String, duration: Double)
    case locked(String)

    init(_ content: ChatContent) {
        switch content.t {
        case "image": self = .image(fileKey: content.fk ?? "", aspect: (content.w ?? 1) / max(content.h ?? 1, 1))
        case "voice": self = .voice(fileKey: content.fk ?? "", duration: content.d ?? 0)
        default: self = .text(content.text ?? "")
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

    func cachedBody(_ msgID: String?) -> ChatBody? {
        guard let msgID else { return nil }
        return decoded[msgID]
    }

    func decode(_ msg: V2TIMMessage, completion: @escaping (ChatBody) -> Void) {
        if let id = msg.msgID, let cached = decoded[id] { completion(cached); return }

        let envelopeData: Data?
        switch msg.elemType.rawValue {
        case 2: envelopeData = msg.customElem?.data          // V2TIM_ELEM_TYPE_CUSTOM
        case 6: envelopeData = msg.cloudCustomData          // V2TIM_ELEM_TYPE_FILE
        default: envelopeData = nil
        }
        guard let data = envelopeData, let env = try? JSONDecoder().decode(Envelope.self, from: data) else {
            finish(msg, .locked("رسالة غير مدعومة"), completion)
            return
        }
        guard env.s == (msg.sender ?? "") else {
            finish(msg, .locked("مرسل غير موثوق"), completion)
            return
        }
        ensureKeys(for: [env.s]) { [weak self] in
            guard let self else { return }
            guard let senderKey = self.keys.key(for: env.s) else {
                self.finish(msg, .locked("ما قدرنا نجيب مفتاح المرسل"), completion)
                return
            }
            do {
                let plain = try MessageCrypto.open(env, myID: self.myID, myKey: self.keys.myKey, senderKey: senderKey)
                let content = try JSONDecoder().decode(ChatContent.self, from: plain)
                self.finish(msg, ChatBody(content), completion)
            } catch {
                self.finish(msg, .locked("🔒 ما تقدر تفتح هالرسالة على هالجهاز"), completion)
            }
        }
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
        case .pending: return "…"
        case .text(let text): return text
        case .image: return "📷 صورة"
        case .voice(_, let duration): return "🎤 رسالة صوتية (\(TimeInterval(duration).callDuration))"
        case .locked(let reason): return reason
        }
    }

    // MARK: - Sending

    /// Returns the created message right away (for optimistic UI); `done` reports the final result.
    @discardableResult
    func send(_ content: ChatContent, attachment: Data? = nil, to target: ChatTarget, members: [String],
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
        if let id = message.msgID {
            let body = ChatBody(content)
            decoded[id] = body
            previews[id] = Self.previewText(body)
        }

        im.sendMessage(
            message: message,
            receiver: target.isGroup ? nil : target.id,
            groupID: target.isGroup ? target.id : nil,
            priority: priority,
            onlineUserOnly: false,
            offlinePushInfo: nil,
            progress: nil,
            succ: { [weak self] in
                done(message, true, nil)
                self?.refreshConversations()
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
