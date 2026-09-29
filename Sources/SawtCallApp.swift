import SwiftUI

@main
struct SawtCallApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(model.call)
                .environmentObject(model.groupCall)
        }
    }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var call: CallManager
    @EnvironmentObject var groupCall: GroupCallManager

    var body: some View {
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
    }
}

struct MainTabView: View {
    @EnvironmentObject var model: AppModel
    @State private var tab = 1

    var body: some View {
        TabView(selection: $tab) {
            RecentsView()
                .tabItem { Label("المكالمات", systemImage: "phone.fill") }
                .tag(0)
            FriendsView()
                .tabItem { Label("الأصدقاء", systemImage: "person.2.fill") }
                .badge(model.requests.count)
                .tag(1)
            GroupsView()
                .tabItem { Label("القروبات", systemImage: "person.3.fill") }
                .tag(2)
            ProfileView()
                .tabItem { Label("حسابي", systemImage: "person.crop.circle.fill") }
                .tag(3)
        }
    }
}
