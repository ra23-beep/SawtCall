import AudioToolbox
import CryptoKit
import Foundation
import ImSDK_Plus
import TXLiteAVSDK_TRTC
import UIKit

/// Group call flow:
/// 1. Caller creates a random group key, joins the TRTC room, and sends a group invite with its X25519 public key.
/// 2. Each member who answers sends back its own public key.
/// 3. Caller seals the group key for that member and publishes it by modifying the invitation.
/// 4. The member opens the key, enables TRTC AES-256-GCM encryption, and joins.
final class GroupCallManager: NSObject, ObservableObject {
    @Published private(set) var state: CallState = .idle
    @Published private(set) var groupID = ""
    @Published private(set) var groupName = ""
    @Published private(set) var inviter = ""
    @Published private(set) var participants: [String] = []
    @Published private(set) var speaking: Set<String> = []
    @Published private(set) var safetyCode = ""
    @Published private(set) var duration: TimeInterval = 0
    @Published private(set) var isHost = false
    @Published var isMuted = false {
        didSet { trtc.muteLocalAudio(isMuted) }
    }
    @Published var isSpeaker = true {
        didSet { trtc.getDeviceManager().setAudioRoute(isSpeaker ? .speakerphone : .earpiece) }
    }

    /// Set by AppModel so a 1-to-1 call and a group call never run at once.
    var isOtherCallBusy: () -> Bool = { false }

    private struct Payload: Codable {
        var app = "sawt-group"
        var room: String?
        var pk: String?
        var name: String?
        var keys: [String: String]?
        var reason: String?
    }

    private let trtc = TRTCCloud.sharedInstance()
    private var sdkAppID = 0
    private(set) var myID = ""
    private var userSig = ""

    private var inviteID: String?
    private var roomID: String?
    private var myKey: Curve25519.KeyAgreement.PrivateKey?
    private var hostPublicKey: String?
    private var groupKey: SymmetricKey?
    private var sealedKeys: [String: String] = [:]
    private var latestData: String?
    private var inRoom = false
    private var everConnected = false
    private var durationTimer: Timer?
    private var ringTimer: Timer?
    private var timeoutWork: DispatchWorkItem?

    override init() {
        super.init()
        trtc.addDelegate(self)
    }

    func configure(sdkAppID: Int, userID: String, userSig: String) {
        self.sdkAppID = sdkAppID
        self.myID = userID
        self.userSig = userSig
    }

    var isBusy: Bool { state != .idle }

    // MARK: - Actions

    func start(groupID: String, name: String, members: [String]) {
        let invitees = members.filter { $0 != myID }
        guard state == .idle, !isOtherCallBusy(), !myID.isEmpty else { return }
        guard !invitees.isEmpty else { return }

        let room = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
        let key = CallCrypto.newKeyPair()
        let gk = GroupCallCrypto.newGroupKey()
        self.groupID = groupID
        groupName = name
        inviter = myID
        roomID = room
        myKey = key
        groupKey = gk
        sealedKeys = [:]
        isHost = true
        state = .outgoing

        let data = encode(Payload(room: room, pk: CallCrypto.publicKeyString(key), name: name))
        let id = V2TIMManager.sharedInstance().inviteInGroup(
            groupID: groupID, inviteeList: invitees, data: data, onlineUserOnly: false, timeout: 45,
            succ: nil,
            fail: { [weak self] code, _ in self?.finish("تعذّر بدء المكالمة (\(code))") }
        )
        guard state == .outgoing else { return }
        inviteID = id
        join(GroupCallCrypto.mediaKeys(groupKey: gk, roomID: room))
        scheduleTimeout(50) { [weak self] in
            guard let self, !self.everConnected else { return }
            self.finish("ما أحد رد")
        }
    }

    func accept() {
        guard state == .incoming, let id = inviteID else { return }
        stopRinging()
        let key = CallCrypto.newKeyPair()
        myKey = key
        state = .connecting
        V2TIMManager.sharedInstance().accept(
            inviteID: id,
            data: encode(Payload(pk: CallCrypto.publicKeyString(key))),
            succ: { [weak self] in self?.tryOpenKey() },
            fail: { [weak self] code, _ in self?.finish("تعذّر الرد (\(code))") }
        )
        scheduleTimeout(20) { [weak self] in
            if self?.state == .connecting, self?.inRoom == false {
                self?.finish("ما وصل مفتاح التشفير")
            }
        }
    }

    func decline() {
        guard state == .incoming, let id = inviteID else { return }
        V2TIMManager.sharedInstance().reject(inviteID: id, data: nil, succ: nil, fail: nil)
        finish(nil)
    }

    func hangUp() {
        switch state {
        case .incoming:
            decline()
        case .outgoing, .connecting, .active:
            if isHost, !everConnected, let id = inviteID {
                V2TIMManager.sharedInstance().cancel(inviteID: id, data: nil, succ: nil, fail: nil)
            }
            finish(state == .active ? "طلعت من المكالمة" : "أُلغيت المكالمة")
        default:
            break
        }
    }

    // MARK: - Keys

    private func tryOpenKey() {
        guard state == .connecting, !inRoom,
              let data = latestData, let payload = decode(data),
              let sealed = payload.keys?[myID],
              let key = myKey, let hostPK = hostPublicKey, let room = roomID
        else { return }
        do {
            let gk = try GroupCallCrypto.open(sealed: sealed, myKey: key, hostPublicKey: hostPK, roomID: room, myID: myID)
            groupKey = gk
            join(GroupCallCrypto.mediaKeys(groupKey: gk, roomID: room))
        } catch {
            finish("فشل فك مفتاح التشفير")
        }
    }

    private func join(_ keys: CallKeys) {
        guard let room = roomID else { return }
        safetyCode = keys.safetyCode

        let config = TRTCPayloadPrivateEncryptionConfig()
        config.encryptionAlgorithm = TRTCEncryptionAlgorithm(rawValue: 1) ?? config.encryptionAlgorithm // AES-256-GCM
        config.encryptionKey = keys.key
        config.encryptionSalt = keys.salt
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
        let volume = TRTCAudioVolumeEvaluateParams()
        volume.interval = 300
        trtc.enableAudioVolumeEvaluation(true, with: volume)
        inRoom = true
        isMuted = false
        isSpeaker = true

        UIApplication.shared.isIdleTimerDisabled = true
    }

    private func finish(_ reason: String?) {
        stopRinging()
        timeoutWork?.cancel()
        timeoutWork = nil
        durationTimer?.invalidate()
        durationTimer = nil
        if inRoom {
            trtc.enableAudioVolumeEvaluation(false, with: TRTCAudioVolumeEvaluateParams())
            trtc.stopLocalAudio()
            trtc.exitRoom()
            inRoom = false
        }
        inviteID = nil
        roomID = nil
        myKey = nil
        hostPublicKey = nil
        groupKey = nil
        sealedKeys = [:]
        latestData = nil
        participants = []
        speaking = []
        safetyCode = ""
        duration = 0
        everConnected = false
        isHost = false
        UIApplication.shared.isIdleTimerDisabled = false

        if let reason {
            state = .ended(reason)
            DispatchQueue.main.asyncAfter(deadline: .now() + 1.8) { [weak self] in
                if case .ended = self?.state { self?.state = .idle }
            }
        } else {
            state = .idle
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
              payload.app == "sawt-group"
        else { return nil }
        return payload
    }

    private func startTimerIfNeeded() {
        guard durationTimer == nil else { return }
        let start = Date()
        durationTimer = Timer.scheduledTimer(withTimeInterval: 1, repeats: true) { [weak self] _ in
            self?.duration = Date().timeIntervalSince(start)
        }
    }
}

// MARK: - Chat signaling

extension GroupCallManager: V2TIMSignalingListener {
    func onReceiveNewInvitation(inviteID: String?, inviter: String?, groupID: String?, inviteeList: [String]?, data: String?) {
        guard let inviteID, let inviter, let groupID, !groupID.isEmpty,
              (inviteeList ?? []).contains(myID),
              let payload = decode(data), let room = payload.room, let pk = payload.pk
        else { return }

        guard state == .idle, !isOtherCallBusy() else {
            V2TIMManager.sharedInstance().reject(
                inviteID: inviteID, data: encode(Payload(reason: "busy")), succ: nil, fail: nil)
            return
        }
        self.inviteID = inviteID
        self.inviter = inviter
        self.groupID = groupID
        groupName = payload.name ?? "قروب"
        roomID = room
        hostPublicKey = pk
        latestData = data
        isHost = false
        state = .incoming
        startRinging()
    }

    func onInviteeAccepted(inviteID: String?, invitee: String?, data: String?) {
        guard isHost, inviteID == self.inviteID, let id = inviteID, let invitee,
              let pk = decode(data)?.pk, let key = myKey, let gk = groupKey, let room = roomID
        else { return }
        guard let sealed = try? GroupCallCrypto.seal(groupKey: gk, hostKey: key, memberPublicKey: pk,
                                                     roomID: room, memberID: invitee)
        else { return }
        sealedKeys[invitee] = sealed
        let payload = Payload(room: room, pk: CallCrypto.publicKeyString(key), name: groupName, keys: sealedKeys)
        V2TIMManager.sharedInstance().modifyInvitation(inviteID: id, data: encode(payload), succ: nil, fail: nil)
    }

    func onInvitationModified(inviteID: String?, data: String?) {
        guard !isHost, inviteID == self.inviteID else { return }
        latestData = data
        tryOpenKey()
    }

    func onInvitationCancelled(inviteID: String?, inviter: String?, data: String?) {
        guard !isHost, inviteID == self.inviteID, state == .incoming || state == .connecting else { return }
        finish("انتهت المكالمة الجماعية")
    }

    func onInvitationTimeout(inviteID: String?, inviteeList: [String]?) {
        guard inviteID == self.inviteID else { return }
        if state == .incoming { finish("مكالمة جماعية فائتة") }
    }
}

// MARK: - TRTC

extension GroupCallManager: TRTCCloudDelegate {
    func onEnterRoom(_ result: Int) {
        guard inRoom else { return }
        if result < 0 {
            finish("فشل الدخول للمكالمة (\(result))")
        } else if !isHost {
            state = .active
            startTimerIfNeeded()
        }
    }

    func onRemoteUserEnterRoom(_ userId: String) {
        guard inRoom else { return }
        if !participants.contains(userId) { participants.append(userId) }
        everConnected = true
        timeoutWork?.cancel()
        state = .active
        startTimerIfNeeded()
    }

    func onRemoteUserLeaveRoom(_ userId: String, reason: Int) {
        guard inRoom else { return }
        participants.removeAll { $0 == userId }
        speaking.remove(userId)
        if participants.isEmpty, everConnected {
            finish("انتهت المكالمة الجماعية")
        }
    }

    func onUserVoiceVolume(_ userVolumes: [TRTCVolumeInfo], totalVolume: Int) {
        guard inRoom else { return }
        var now: Set<String> = []
        for info in userVolumes where info.volume > 18 {
            let id = (info.userId?.isEmpty ?? true) ? myID : info.userId!
            now.insert(id)
        }
        if now != speaking { speaking = now }
    }
}
