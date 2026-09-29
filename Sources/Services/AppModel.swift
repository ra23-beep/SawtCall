import Foundation
import ImSDK_Plus

struct Friend: Identifiable, Hashable {
    let id: String
    let remark: String?
    var nickname: String?

    var title: String {
        if let remark, !remark.isEmpty { return remark }
        if let nickname, !nickname.isEmpty { return nickname }
        return id
    }
}

struct ChatGroup: Identifiable, Hashable {
    let id: String
    var name: String
    var owner: String?
    var members: [String] = []
}

/// Login, friends, friend requests and groups on top of Tencent Cloud Chat.
final class AppModel: NSObject, ObservableObject {
    @Published private(set) var currentUser: String?
    @Published private(set) var friends: [Friend] = []
    @Published private(set) var requests: [V2TIMFriendApplication] = []
    @Published private(set) var groups: [ChatGroup] = []
    @Published private(set) var isLoading = false
    @Published private(set) var nicknames: [String: String] = [:]
    @Published private(set) var myNickname = ""
    @Published var alert: String?

    let call = CallManager()
    let groupCall = GroupCallManager()
    let chat = ChatService()
    let screen = ScreenShareManager()
    private var initializedAppID: Int?

    override init() {
        super.init()
        call.isOtherCallBusy = { [weak self] in self?.groupCall.isBusy ?? false }
        groupCall.isOtherCallBusy = { [weak self] in (self?.call.state ?? .idle) != .idle }
    }

    private enum Keys {
        static let appID = "sdkAppID"
        static let userID = "userID"
        static let secret = "secretKey"
        static let nickname = "nickname"
    }

    var savedNickname: String {
        UserDefaults.standard.string(forKey: Keys.nickname) ?? ""
    }

    var needsAppID: Bool { BuildConfig.sdkAppID <= 0 }
    var needsSecret: Bool { BuildConfig.secretKey.isEmpty }

    /// Best name to show for a user ID (remark > nickname > ID).
    func displayName(for userID: String) -> String {
        if let friend = friends.first(where: { $0.id == userID }) { return friend.title }
        if let nick = nicknames[userID], !nick.isEmpty { return nick }
        return userID
    }

    var savedAppID: Int {
        if BuildConfig.sdkAppID > 0 { return BuildConfig.sdkAppID }
        return UserDefaults.standard.integer(forKey: Keys.appID)
    }

    var savedSecret: String {
        if !BuildConfig.secretKey.isEmpty { return BuildConfig.secretKey }
        return Keychain.get(Keys.secret) ?? ""
    }

    var savedUserID: String {
        UserDefaults.standard.string(forKey: Keys.userID) ?? ""
    }

    private var im: V2TIMManager { V2TIMManager.sharedInstance() }

    // MARK: - Session

    func autoLogin() {
        guard currentUser == nil, !isLoading, !savedUserID.isEmpty, savedAppID > 0, !savedSecret.isEmpty else { return }
        login(appID: savedAppID, secret: savedSecret, userID: savedUserID, nickname: savedNickname)
    }

    func login(appID: Int, secret: String, userID rawUserID: String, nickname rawNickname: String) {
        let nickname = rawNickname.trimmingCharacters(in: .whitespacesAndNewlines)
        let userID = rawUserID.trimmingCharacters(in: .whitespacesAndNewlines)
        let secret = secret.trimmingCharacters(in: .whitespacesAndNewlines)
        guard appID > 0, !secret.isEmpty else {
            alert = "اكتب SDKAppID و SecretKey من لوحة Tencent Cloud"
            return
        }
        guard Self.isValidUserID(userID) else {
            alert = "المعرّف لازم يكون حروف إنجليزية أو أرقام أو _ - (حتى 32 حرف)"
            return
        }
        guard let sig = UserSig.generate(sdkAppID: appID, secretKey: secret, userID: userID) else {
            alert = "تعذّر إنشاء UserSig"
            return
        }

        if initializedAppID != appID {
            if initializedAppID != nil { im.unInitSDK() }
            let config = V2TIMSDKConfig()
            config.logLevel = V2TIMLogLevel(rawValue: 5) ?? config.logLevel // warnings only
            guard im.initSDK(Int32(appID), config: config) else {
                alert = "تعذّر تشغيل Tencent Chat SDK — تأكد من SDKAppID"
                return
            }
            initializedAppID = appID
            im.removeIMSDKListener(listener: self)
            im.removeFriendListener(listener: self)
            im.removeSignalingListener(listener: call)
            im.removeSignalingListener(listener: groupCall)
            im.removeGroupListener(listener: self)
            im.addIMSDKListener(listener: self)
            im.addFriendListener(listener: self)
            im.addSignalingListener(listener: call)
            im.addSignalingListener(listener: groupCall)
            im.addGroupListener(listener: self)
            im.removeAdvancedMsgListener(listener: chat)
            im.addAdvancedMsgListener(listener: chat)
        }

        isLoading = true
        im.login(userID: userID, userSig: sig, succ: { [weak self] in
            guard let self else { return }
            self.isLoading = false
            UserDefaults.standard.set(appID, forKey: Keys.appID)
            UserDefaults.standard.set(userID, forKey: Keys.userID)
            Keychain.set(secret, for: Keys.secret)
            self.call.configure(sdkAppID: appID, userID: userID, userSig: sig)
            self.groupCall.configure(sdkAppID: appID, userID: userID, userSig: sig)
            self.chat.configure(userID: userID)
            self.chat.refreshConversations()
            self.currentUser = userID
            if !nickname.isEmpty { self.setNickname(nickname) }
            self.myNickname = nickname
            self.refreshAll()
        }, fail: { [weak self] code, desc in
            self?.isLoading = false
            self?.alert = "فشل تسجيل الدخول (\(code)): \(desc ?? "")"
        })
    }

    func logout() {
        call.hangUp()
        groupCall.hangUp()
        im.logout(succ: nil, fail: nil)
        UserDefaults.standard.removeObject(forKey: Keys.userID)
        currentUser = nil
        friends = []
        requests = []
        groups = []
    }

    func setNickname(_ name: String) {
        let name = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let info = V2TIMUserFullInfo()
        info.nickName = name
        im.setSelfInfo(info: info, succ: { [weak self] in
            UserDefaults.standard.set(name, forKey: Keys.nickname)
            self?.myNickname = name
        }, fail: { [weak self] code, desc in
            self?.alert = "تعذّر حفظ الاسم (\(code)): \(desc ?? "")"
        })
    }

    static func isValidUserID(_ id: String) -> Bool {
        guard !id.isEmpty, id.utf8.count <= 32 else { return false }
        return id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }

    // MARK: - Friends

    func refreshAll() {
        refreshFriends()
        refreshRequests()
        refreshGroups()
    }

    // MARK: - Groups

    func refreshGroups() {
        im.getJoinedGroupList(succ: { [weak self] list in
            guard let self else { return }
            let old = Dictionary(uniqueKeysWithValues: self.groups.map { ($0.id, $0.members) })
            self.groups = (list ?? []).compactMap { info -> ChatGroup? in
                guard let id = info.groupID else { return nil }
                return ChatGroup(id: id, name: info.groupName ?? "قروب", owner: info.owner, members: old[id] ?? [])
            }
            .sorted { $0.name.localizedCaseInsensitiveCompare($1.name) == .orderedAscending }
            self.groups.forEach { self.refreshMembers(of: $0.id) }
        }, fail: { _, _ in })
    }

    func refreshMembers(of groupID: String) {
        im.getGroupMemberList(groupID, filter: 0, nextSeq: 0, succ: { [weak self] _, members in
            guard let self, let index = self.groups.firstIndex(where: { $0.id == groupID }) else { return }
            let ids = (members ?? []).compactMap { $0.userID }
            self.groups[index].members = ids
            for member in members ?? [] {
                if let id = member.userID, let nick = member.nickName, !nick.isEmpty, self.nicknames[id] == nil {
                    self.nicknames[id] = nick
                }
            }
        }, fail: { _, _ in })
    }

    func createGroup(name rawName: String, members: [String], completion: @escaping (Bool) -> Void) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else {
            alert = "اكتب اسم للقروب"
            completion(false)
            return
        }
        guard !members.isEmpty else {
            alert = "اختار صديق واحد على الأقل"
            completion(false)
            return
        }
        let info = V2TIMGroupInfo()
        info.groupType = "Work" // private group: members are added directly
        info.groupName = name
        let memberList: [V2TIMCreateGroupMemberInfo] = members.map { id in
            let m = V2TIMCreateGroupMemberInfo()
            m.userID = id
            m.role = 200 // V2TIM_GROUP_MEMBER_ROLE_MEMBER
            return m
        }
        im.createGroup(info: info, memberList: memberList, succ: { [weak self] _ in
            self?.refreshGroups()
            completion(true)
        }, fail: { [weak self] code, desc in
            self?.alert = "تعذّر إنشاء القروب (\(code)): \(desc ?? "")"
            completion(false)
        })
    }

    func addMembers(_ ids: [String], to group: ChatGroup) {
        guard !ids.isEmpty else { return }
        im.inviteUserToGroup(groupID: group.id, userList: ids, succ: { [weak self] _ in
            self?.refreshMembers(of: group.id)
        }, fail: { [weak self] code, desc in
            self?.alert = "تعذّر الإضافة (\(code)): \(desc ?? "")"
        })
    }

    func leaveGroup(_ group: ChatGroup) {
        let done: V2TIMSucc = { [weak self] in self?.refreshGroups() }
        let fail: V2TIMFail = { [weak self] code, desc in
            self?.alert = "تعذّر الخروج من القروب (\(code)): \(desc ?? "")"
        }
        if group.owner == currentUser {
            im.dismissGroup(groupID: group.id, succ: done, fail: fail)
        } else {
            im.quitGroup(groupID: group.id, succ: done, fail: fail)
        }
    }

    func startGroupCall(_ group: ChatGroup) {
        guard group.members.count > 1 else {
            alert = "القروب ما فيه أحد غيرك"
            return
        }
        groupCall.start(groupID: group.id, name: group.name, members: group.members)
    }

    func refreshFriends() {
        im.getFriendList(succ: { [weak self] list in
            guard let self else { return }
            self.friends = (list ?? [])
                .compactMap { info -> Friend? in
                    guard let id = info.userID else { return nil }
                    return Friend(id: id, remark: info.friendRemark, nickname: self.nicknames[id])
                }
                .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
            self.loadNicknames(self.friends.map(\.id))
        }, fail: { [weak self] code, desc in
            self?.alert = "تعذّر جلب الأصدقاء (\(code)): \(desc ?? "")"
        })
    }

    /// Fetches nicknames for users (friends, callers) we don't know yet.
    func loadNicknames(_ ids: [String]) {
        let missing = Array(Set(ids.filter { nicknames[$0] == nil }))
        guard !missing.isEmpty else { return }
        im.getUsersInfo(missing, succ: { [weak self] infos in
            guard let self else { return }
            for info in infos ?? [] {
                guard let id = info.userID else { continue }
                self.nicknames[id] = info.nickName ?? ""
            }
            self.friends = self.friends.map { friend in
                var updated = friend
                updated.nickname = self.nicknames[friend.id]
                return updated
            }
        }, fail: { _, _ in })
    }

    func refreshRequests() {
        im.getFriendApplicationList(succ: { [weak self] result in
            let all = (result?.applicationList as? [V2TIMFriendApplication]) ?? []
            // 1 = V2TIM_FRIEND_APPLICATION_COME_IN (requests sent to me)
            self?.requests = all.filter { $0.type.rawValue == 1 }
        }, fail: { _, _ in })
    }

    func addFriend(_ rawID: String, completion: @escaping (Bool) -> Void) {
        let id = rawID.trimmingCharacters(in: .whitespacesAndNewlines)
        guard Self.isValidUserID(id), id != currentUser else {
            alert = "اكتب معرّف صحيح لصديقك"
            completion(false)
            return
        }
        let application = V2TIMFriendAddApplication()
        application.userID = id
        application.addType = V2TIMFriendType(rawValue: 2) ?? application.addType // both ways
        application.addSource = "AddSource_Type_iOS"
        application.addWording = "\(myNickname.isEmpty ? (currentUser ?? "") : myNickname) يبي يضيفك"
        im.addFriend(application: application, succ: { [weak self] result in
            let code = result?.resultCode ?? 0
            switch code {
            case 0:
                self?.alert = "تمت إضافة \(id)"
                self?.refreshFriends()
                completion(true)
            case 30539:
                self?.alert = "انرسل طلب الصداقة لـ \(id). أول ما يقبل بيطلع عندك."
                completion(true)
            default:
                self?.alert = "ما قدرنا نضيف \(id) (\(code)): \(result?.resultInfo ?? "")"
                completion(false)
            }
        }, fail: { [weak self] code, desc in
            self?.alert = "ما قدرنا نضيف \(id) (\(code)): \(desc ?? "")"
            completion(false)
        })
    }

    func acceptRequest(_ application: V2TIMFriendApplication) {
        // 1 = V2TIM_FRIEND_ACCEPT_AGREE_AND_ADD
        let type = V2TIMFriendAcceptType(rawValue: 1) ?? .init(rawValue: 0)!
        im.acceptFriendApplication(application: application, acceptType: type, succ: { [weak self] _ in
            self?.refreshAll()
        }, fail: { [weak self] code, desc in
            self?.alert = "تعذّر القبول (\(code)): \(desc ?? "")"
        })
    }

    func refuseRequest(_ application: V2TIMFriendApplication) {
        im.refuseFriendApplication(application: application, succ: { [weak self] _ in
            self?.refreshRequests()
        }, fail: { [weak self] code, desc in
            self?.alert = "تعذّر الرفض (\(code)): \(desc ?? "")"
        })
    }

    func removeFriend(_ id: String) {
        let both = V2TIMFriendType(rawValue: 2) ?? .init(rawValue: 1)!
        im.deleteFromFriendList(userIDList: [id], deleteType: both, succ: { [weak self] _ in
            self?.refreshFriends()
        }, fail: { [weak self] code, desc in
            self?.alert = "تعذّر الحذف (\(code)): \(desc ?? "")"
        })
    }
}

// MARK: - SDK listeners

extension AppModel: V2TIMSDKListener {
    func onKickedOffline() {
        logout()
        alert = "دخلت بنفس المعرّف من جهاز ثاني"
    }

    func onUserSigExpired() {
        let id = savedUserID
        currentUser = nil
        login(appID: savedAppID, secret: savedSecret, userID: id, nickname: savedNickname)
    }
}

extension AppModel: V2TIMGroupListener {
    func onGroupCreated(groupID: String?) { refreshGroups() }
    func onGroupDismissed(groupID: String?, opUser: V2TIMGroupMemberInfo?) { refreshGroups() }
    func onQuitFromGroup(groupID: String?) { refreshGroups() }

    func onMemberInvited(groupID: String?, opUser: V2TIMGroupMemberInfo?, memberList: [V2TIMGroupMemberInfo]?) {
        refreshGroups()
    }

    func onMemberKicked(groupID: String?, opUser: V2TIMGroupMemberInfo?, memberList: [V2TIMGroupMemberInfo]?) {
        refreshGroups()
    }

    func onMemberEnter(groupID: String?, memberList: [V2TIMGroupMemberInfo]?) {
        if let groupID { refreshMembers(of: groupID) }
    }

    func onMemberLeave(groupID: String?, member: V2TIMGroupMemberInfo?) {
        if let groupID { refreshMembers(of: groupID) }
    }
}

extension AppModel: V2TIMFriendshipListener {
    func onFriendApplicationListAdded(applicationList: [V2TIMFriendApplication]?) {
        refreshRequests()
    }

    func onFriendApplicationListDeleted(userIDList: [Any]?) {
        refreshRequests()
    }

    func onFriendListAdded(infoList: [V2TIMFriendInfo]?) {
        refreshFriends()
    }

    func onFriendListDeleted(userIDList: [Any]?) {
        refreshFriends()
    }
}
