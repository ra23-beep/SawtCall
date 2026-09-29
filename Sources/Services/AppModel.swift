import Foundation
import ImSDK_Plus

struct Friend: Identifiable, Hashable {
    let id: String
    let remark: String?

    var title: String {
        if let remark, !remark.isEmpty { return remark }
        return id
    }
}

/// Login, friends and friend requests on top of Tencent Cloud Chat.
final class AppModel: NSObject, ObservableObject {
    @Published private(set) var currentUser: String?
    @Published private(set) var friends: [Friend] = []
    @Published private(set) var requests: [V2TIMFriendApplication] = []
    @Published private(set) var isLoading = false
    @Published var alert: String?

    let call = CallManager()
    private var initializedAppID: Int?

    private enum Keys {
        static let appID = "sdkAppID"
        static let userID = "userID"
        static let secret = "secretKey"
    }

    var savedAppID: Int {
        let stored = UserDefaults.standard.integer(forKey: Keys.appID)
        return stored > 0 ? stored : BuildConfig.sdkAppID
    }

    var savedSecret: String {
        Keychain.get(Keys.secret) ?? BuildConfig.secretKey
    }

    var savedUserID: String {
        UserDefaults.standard.string(forKey: Keys.userID) ?? ""
    }

    var hasBuiltInKeys: Bool {
        BuildConfig.sdkAppID > 0 && !BuildConfig.secretKey.isEmpty
    }

    private var im: V2TIMManager { V2TIMManager.sharedInstance() }

    // MARK: - Session

    func autoLogin() {
        guard currentUser == nil, !isLoading, !savedUserID.isEmpty, savedAppID > 0, !savedSecret.isEmpty else { return }
        login(appID: savedAppID, secret: savedSecret, userID: savedUserID)
    }

    func login(appID: Int, secret: String, userID rawUserID: String) {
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
            im.addIMSDKListener(listener: self)
            im.addFriendListener(listener: self)
            im.addSignalingListener(listener: call)
        }

        isLoading = true
        im.login(userID: userID, userSig: sig, succ: { [weak self] in
            guard let self else { return }
            self.isLoading = false
            UserDefaults.standard.set(appID, forKey: Keys.appID)
            UserDefaults.standard.set(userID, forKey: Keys.userID)
            Keychain.set(secret, for: Keys.secret)
            self.call.configure(sdkAppID: appID, userID: userID, userSig: sig)
            self.currentUser = userID
            self.refreshAll()
        }, fail: { [weak self] code, desc in
            self?.isLoading = false
            self?.alert = "فشل تسجيل الدخول (\(code)): \(desc ?? "")"
        })
    }

    func logout() {
        call.hangUp()
        im.logout(succ: nil, fail: nil)
        UserDefaults.standard.removeObject(forKey: Keys.userID)
        currentUser = nil
        friends = []
        requests = []
    }

    static func isValidUserID(_ id: String) -> Bool {
        guard !id.isEmpty, id.utf8.count <= 32 else { return false }
        return id.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
    }

    // MARK: - Friends

    func refreshAll() {
        refreshFriends()
        refreshRequests()
    }

    func refreshFriends() {
        im.getFriendList(succ: { [weak self] list in
            self?.friends = (list ?? [])
                .compactMap { info -> Friend? in
                    guard let id = info.userID else { return nil }
                    return Friend(id: id, remark: info.friendRemark)
                }
                .sorted { $0.title.localizedCaseInsensitiveCompare($1.title) == .orderedAscending }
        }, fail: { [weak self] code, desc in
            self?.alert = "تعذّر جلب الأصدقاء (\(code)): \(desc ?? "")"
        })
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
        application.addWording = "\(currentUser ?? "") يبي يضيفك"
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
        login(appID: savedAppID, secret: savedSecret, userID: id)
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
