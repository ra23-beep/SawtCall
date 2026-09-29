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
}

/// One open conversation: history paging, live incoming messages, sending.
final class ChatViewModel: ObservableObject {
    @Published private(set) var messages: [ChatMessage] = []
    @Published private(set) var canLoadMore = true
    @Published private(set) var isLoading = false
    @Published var notice: String?

    let target: ChatTarget
    private let service: ChatService
    private let members: () -> [String]
    private var raws: [String: V2TIMMessage] = [:]
    private var oldest: V2TIMMessage?
    private var finished: [String: Bool] = [:]
    private var observer: NSObjectProtocol?

    init(target: ChatTarget, service: ChatService, members: @escaping () -> [String]) {
        self.target = target
        self.service = service
        self.members = members
    }

    deinit {
        if let observer { NotificationCenter.default.removeObserver(observer) }
    }

    func start() {
        guard observer == nil else { return }
        observer = NotificationCenter.default.addObserver(forName: .sawtNewMessage, object: nil, queue: .main) { [weak self] note in
            guard let self, let msg = note.object as? V2TIMMessage, self.belongs(msg) else { return }
            self.insert([msg], atEnd: true)
            self.service.markRead(self.target)
        }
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
            fresh.append(ChatMessage(
                id: id,
                sender: msg.sender ?? "",
                isSelf: msg.isSelf,
                date: msg.timestamp ?? Date(),
                body: service.cachedBody(id) ?? .pending,
                status: status
            ))
            if service.cachedBody(id) == nil {
                service.decode(msg) { [weak self] body in self?.update(id) { $0.body = body } }
            }
        }
        if atEnd { messages.append(contentsOf: fresh) } else { messages.insert(contentsOf: fresh, at: 0) }
    }

    private func update(_ id: String, _ change: (inout ChatMessage) -> Void) {
        guard let index = messages.firstIndex(where: { $0.id == id }) else { return }
        change(&messages[index])
    }

    // MARK: - Sending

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

    private func send(_ content: ChatContent, attachment: Data?) {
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
            if !missing.isEmpty {
                self.notice = "\(missing.count) من أعضاء القروب ما يقدرون يقرون الرسالة لأنهم على نسخة قديمة."
            }
            guard let id = msg.msgID else { return }
            self.raws[id] = msg
            self.messages.append(ChatMessage(
                id: id, sender: self.service.myID, isSelf: true, date: Date(),
                body: self.service.cachedBody(id) ?? .pending,
                status: self.finished[id].map { $0 ? ChatMessage.Status.sent : ChatMessage.Status.failed } ?? ChatMessage.Status.sending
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
