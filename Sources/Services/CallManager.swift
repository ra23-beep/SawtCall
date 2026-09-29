import AudioToolbox
import CryptoKit
import Foundation
import ImSDK_Plus
import TXLiteAVSDK_TRTC
import UIKit

enum CallState: Equatable {
    case idle
    case outgoing
    case incoming
    case connecting
    case active
    case ended(String)
}

struct CallRecord: Codable, Identifiable {
    enum Status: String, Codable {
        case answered, missed, declined, notAnswered
    }

    var id = UUID()
    let peerID: String
    let outgoing: Bool
    let date: Date
    let duration: TimeInterval
    let status: Status
}

/// Call flow:
/// 1. Caller sends a Chat signaling invite carrying a room ID + an ephemeral X25519 public key.
/// 2. Callee accepts with its own ephemeral public key.
/// 3. Both derive the same AES-256-GCM key locally, enable TRTC payload encryption, and join the TRTC room.
final class CallManager: NSObject, ObservableObject {
    @Published private(set) var state: CallState = .idle
    @Published private(set) var peerID = ""
    @Published private(set) var safetyCode = ""
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var history: [CallRecord] = []
    @Published var isMuted = false {
        didSet { trtc.muteLocalAudio(isMuted) }
    }
    @Published var isSpeaker = false {
        didSet { trtc.getDeviceManager().setAudioRoute(isSpeaker ? .speakerphone : .earpiece) }
    }

    /// Set by AppModel so a 1-to-1 call and a group call never run at once.
    var isOtherCallBusy: () -> Bool = { false }

    private struct Payload: Codable {
        var app = "sawt"
        var room: String?
        var pk: String?
        var reason: String?
    }

    private let trtc = TRTCCloud.sharedInstance()
    private var sdkAppID = 0
    private var myID = ""
    private var userSig = ""

    private var inviteID: String?
    private var roomID: String?
    private var myKey: Curve25519.KeyAgreement.PrivateKey?
    private var peerPublicKey: String?
    private var inRoom = false
    private var durationTimer: Timer?
    private var ringTimer: Timer?
    private var timeoutWork: DispatchWorkItem?

    // Bookkeeping for the call history entry of the current call.
    private var callStarted: Date?
    private var isOutgoingCall = false
    private var wasConnected = false
    private var declinedByMe = false

    override init() {
        super.init()
        trtc.addDelegate(self)
    }

    func configure(sdkAppID: Int, userID: String, userSig: String) {
        self.sdkAppID = sdkAppID
        self.myID = userID
        self.userSig = userSig
        loadHistory()
    }

    func clearHistory() {
        history = []
        saveHistory()
    }

    // MARK: - Actions

    func startCall(to peer: String) {
        guard state == .idle, !isOtherCallBusy(), !myID.isEmpty, peer != myID else { return }
        let room = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let key = CallCrypto.newKeyPair()
        peerID = peer
        roomID = room
        myKey = key
        beginRecord(outgoing: true)
        state = .outgoing

        let data = encode(Payload(room: room, pk: CallCrypto.publicKeyString(key)))
        let id = V2TIMManager.sharedInstance().invite(
            invitee: peer, data: data, onlineUserOnly: false, offlinePushInfo: nil, timeout: 30,
            succ: nil,
            fail: { [weak self] code, _ in self?.finish("تعذّر الاتصال (\(code))") }
        )
        if state == .outgoing { inviteID = id }
        scheduleTimeout(35) { [weak self] in
            if self?.state == .outgoing { self?.hangUp() }
        }
    }

    func accept() {
        guard state == .incoming, let id = inviteID, let room = roomID, let peerKey = peerPublicKey else { return }
        stopRinging()
        state = .connecting
        let key = CallCrypto.newKeyPair()
        let keys: CallKeys
        do {
            keys = try CallCrypto.derive(myKey: key, peerPublicKey: peerKey, roomID: room, callerID: peerID, calleeID: myID)
        } catch {
            V2TIMManager.sharedInstance().reject(inviteID: id, data: nil, succ: nil, fail: nil)
            finish("فشل تبادل مفاتيح التشفير")
            return
        }
        V2TIMManager.sharedInstance().accept(
            inviteID: id,
            data: encode(Payload(room: room, pk: CallCrypto.publicKeyString(key))),
            succ: { [weak self] in self?.join(keys) },
            fail: { [weak self] code, _ in self?.finish("تعذّر الرد (\(code))") }
        )
    }

    func decline() {
        guard state == .incoming, let id = inviteID else { return }
        V2TIMManager.sharedInstance().reject(inviteID: id, data: nil, succ: nil, fail: nil)
        declinedByMe = true
        finish(nil)
    }

    func hangUp() {
        switch state {
        case .outgoing:
            if let id = inviteID {
                V2TIMManager.sharedInstance().cancel(inviteID: id, data: nil, succ: nil, fail: nil)
            }
            finish("أُلغيت المكالمة")
        case .incoming:
            decline()
        case .connecting, .active:
            finish("انتهت المكالمة")
        default:
            break
        }
    }

    // MARK: - Room

    private func join(_ keys: CallKeys) {
        guard let room = roomID else { return }
        safetyCode = keys.safetyCode
        state = .connecting

        let config = TRTCPayloadPrivateEncryptionConfig()
        config.encryptionAlgorithm = TRTCEncryptionAlgorithm(rawValue: 1) ?? config.encryptionAlgorithm // AES-256-GCM
        config.encryptionKey = keys.key
        config.encryptionSalt = keys.salt
        // Refuse to place the call at all if encryption can't be turned on.
        guard trtc.enablePayloadPrivateEncryption(true, params: config) == 0 else {
            finish("تعذّر تفعيل التشفير، أُلغيت المكالمة")
            return
        }

        let params = TRTCParams()
        params.sdkAppId = UInt32(sdkAppID)
        params.userId = myID
        params.userSig = userSig
        params.strRoomId = room
        params.role = .anchor
        trtc.enterRoom(params, appScene: .videoCall) // video scene so screen sharing can ride along
        trtc.startLocalAudio(.speech)
        inRoom = true
        isMuted = false
        isSpeaker = false

        UIApplication.shared.isIdleTimerDisabled = true
        UIDevice.current.isProximityMonitoringEnabled = true
        scheduleTimeout(25) { [weak self] in
            if self?.state == .connecting { self?.finish("تعذّر الاتصال بصديقك") }
        }
    }

    private func finish(_ reason: String?) {
        endRecord()
        stopRinging()
        timeoutWork?.cancel()
        timeoutWork = nil
        durationTimer?.invalidate()
        durationTimer = nil
        if inRoom {
            trtc.stopLocalAudio()
            trtc.exitRoom()
            inRoom = false
        }
        inviteID = nil
        roomID = nil
        myKey = nil
        peerPublicKey = nil
        safetyCode = ""
        duration = 0
        UIApplication.shared.isIdleTimerDisabled = false
        UIDevice.current.isProximityMonitoringEnabled = false

        if let reason {
            state = .ended(reason)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
                if case .ended = self?.state { self?.state = .idle }
            }
        } else {
            state = .idle
        }
    }

    // MARK: - History

    private var historyKey: String { "callHistory.\(myID)" }

    private func beginRecord(outgoing: Bool) {
        callStarted = Date()
        isOutgoingCall = outgoing
        wasConnected = false
        declinedByMe = false
    }

    private func endRecord() {
        guard let started = callStarted, !peerID.isEmpty else { return }
        callStarted = nil
        let status: CallRecord.Status
        if wasConnected {
            status = .answered
        } else if isOutgoingCall {
            status = .notAnswered
        } else {
            status = declinedByMe ? .declined : .missed
        }
        let record = CallRecord(peerID: peerID, outgoing: isOutgoingCall, date: started,
                                duration: wasConnected ? duration : 0, status: status)
        history.insert(record, at: 0)
        if history.count > 200 { history.removeLast(history.count - 200) }
        saveHistory()
    }

    private func loadHistory() {
        guard let data = UserDefaults.standard.data(forKey: historyKey),
              let saved = try? JSONDecoder().decode([CallRecord].self, from: data)
        else { history = []; return }
        history = saved
    }

    private func saveHistory() {
        if let data = try? JSONEncoder().encode(history) {
            UserDefaults.standard.set(data, forKey: historyKey)
        }
    }

    // MARK: - Helpers

    private func scheduleTimeout(_ seconds: Double, _ block: @escaping () -> Void) {
        timeoutWork?.cancel()
        let work = DispatchWorkItem(block: block)
        timeoutWork = work
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds, execute: work)
    }

    private func startRinging() {
        stopRinging()
        let ring = {
            AudioServicesPlayAlertSound(SystemSoundID(1005))
            AudioServicesPlaySystemSound(kSystemSoundID_Vibrate)
        }
        ring()
        ringTimer = Timer.scheduledTimer(withTimeInterval: 2.5, repeats: true) { _ in ring() }
    }

    private func stopRinging() {
        ringTimer?.invalidate()
        ringTimer = nil
    }

    private func encode(_ payload: Payload) -> String {
        guard let data = try? JSONEncoder().encode(payload) else { return "" }
        return String(data: data, encoding: .utf8) ?? ""
    }

    private func decode(_ string: String?) -> Payload? {
        guard let data = string?.data(using: .utf8),
              let payload = try? JSONDecoder().decode(Payload.self, from: data),
              payload.app == "sawt"
        else { return nil }
        return payload
    }
}

// MARK: - Chat signaling

extension CallManager: V2TIMSignalingListener {
    func onReceiveNewInvitation(inviteID: String?, inviter: String?, groupID: String?, inviteeList: [String]?, data: String?) {
        guard let inviteID, let inviter, groupID?.isEmpty ?? true,
              let payload = decode(data), let room = payload.room, let pk = payload.pk
        else { return }

        guard state == .idle, !isOtherCallBusy() else {
            V2TIMManager.sharedInstance().reject(
                inviteID: inviteID, data: encode(Payload(reason: "busy")), succ: nil, fail: nil)
            return
        }
        self.inviteID = inviteID
        peerID = inviter
        roomID = room
        peerPublicKey = pk
        beginRecord(outgoing: false)
        state = .incoming
        startRinging()
    }

    func onInviteeAccepted(inviteID: String?, invitee: String?, data: String?) {
        guard state == .outgoing, inviteID == self.inviteID,
              let key = myKey, let room = roomID, let pk = decode(data)?.pk
        else { return }
        do {
            let keys = try CallCrypto.derive(myKey: key, peerPublicKey: pk, roomID: room, callerID: myID, calleeID: peerID)
            join(keys)
        } catch {
            finish("فشل تبادل مفاتيح التشفير")
        }
    }

    func onInviteeRejected(inviteID: String?, invitee: String?, data: String?) {
        guard state == .outgoing, inviteID == self.inviteID else { return }
        finish(decode(data)?.reason == "busy" ? "الخط مشغول" : "رفض المكالمة")
    }

    func onInvitationCancelled(inviteID: String?, inviter: String?, data: String?) {
        guard state == .incoming, inviteID == self.inviteID else { return }
        finish("مكالمة فائتة")
    }

    func onInvitationTimeout(inviteID: String?, inviteeList: [String]?) {
        guard inviteID == self.inviteID else { return }
        if state == .incoming { finish("مكالمة فائتة") }
        if state == .outgoing { finish("ما في رد") }
    }
}

// MARK: - TRTC

extension CallManager: TRTCCloudDelegate {
    func onEnterRoom(_ result: Int) {
        guard inRoom else { return }
        if result < 0 { finish("فشل الدخول للمكالمة (\(result))") }
    }

    func onRemoteUserEnterRoom(_ userId: String) {
        guard userId == peerID, state == .connecting else { return }
        timeoutWork?.cancel()
        wasConnected = true
        state = .active
        let start = Date()
        durationTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.duration = Date().timeIntervalSince(start)
        }
    }

    func onRemoteUserLeaveRoom(_ userId: String, reason: Int) {
        guard userId == peerID, inRoom else { return }
        finish("انتهت المكالمة")
    }
}
