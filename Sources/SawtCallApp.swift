import SwiftUI

@main
struct SawtCallApp: App {
    @StateObject private var model = AppModel()
    @StateObject private var lock = AppLock()

    init() {
        UIDirection.applyToUIKit()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(model.call)
                .environmentObject(model.groupCall)
                .environmentObject(model.chat)
                .environmentObject(model.screen)
                .environmentObject(lock)
                .appDirection()
        }
    }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var call: CallManager
    @EnvironmentObject var groupCall: GroupCallManager
    @EnvironmentObject var chat: ChatService
    @EnvironmentObject var lock: AppLock
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        ZStack {
            Group {
                if model.currentUser == nil {
                    LoginView()
                } else {
                    MainTabView()
                }
            }
            .fullScreenCover(isPresented: Binding(
                get: { call.state != .idle || groupCall.state != .idle },
                set: { _ in }
            )) {
                Group {
                    if groupCall.state != .idle {
                        GroupCallView()
                    } else {
                        CallView()
                    }
                }
                .environmentObject(model)
                .environmentObject(call)
                .environmentObject(groupCall)
                .environmentObject(model.screen)
                .appDirection()
            }
            .onChange(of: groupCall.participants) { ids in
                model.loadNicknames(ids + [groupCall.inviter])
            }
            .alert(
                model.alert ?? "",
                isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })
            ) {
                Button("تمام", role: .cancel) {}
            }
            .onChange(of: call.peerID) { id in
                if !id.isEmpty { model.loadNicknames([id]) }
            }
            .onAppear { model.autoLogin() }

            // Hide chats in the app switcher.
            if scenePhase != .active, model.currentUser != nil {
                ZStack {
                    Rectangle().fill(.ultraThinMaterial).ignoresSafeArea()
                    Image(systemName: "lock.fill")
                        .font(.system(size: 44, weight: .bold))
                        .foregroundStyle(Theme.gradient)
                }
                .zIndex(2)
            }

            // Don't lock over a ringing/active call.
            if lock.locked && call.state == .idle && groupCall.state == .idle {
                LockScreen()
                    .transition(.opacity)
                    .zIndex(1)
            }
        }
        .onChange(of: scenePhase) { phase in
            if phase == .background { lock.lockIfNeeded() }
        }
    }
}

struct MainTabView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var chat: ChatService
    @State private var tab = 0

    var body: some View {
        TabView(selection: $tab) {
            ConversationsView()
                .tabItem { Label("المحادثات", systemImage: "bubble.left.and.bubble.right.fill") }
                .badge(chat.totalUnread)
                .tag(0)
            RecentsView()
                .tabItem { Label("المكالمات", systemImage: "phone.fill") }
                .tag(1)
            FriendsView()
                .tabItem { Label("الأصدقاء", systemImage: "person.2.fill") }
                .badge(model.requests.count)
                .tag(2)
            GroupsView()
                .tabItem { Label("القروبات", systemImage: "person.3.fill") }
                .tag(3)
            ProfileView()
                .tabItem { Label("حسابي", systemImage: "person.crop.circle.fill") }
                .tag(4)
        }
    }
}
