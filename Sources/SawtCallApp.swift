import SwiftUI

@main
struct SawtCallApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(model.call)
        }
    }
}

struct RootView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var call: CallManager

    var body: some View {
        Group {
            if model.currentUser == nil {
                LoginView()
            } else {
                MainTabView()
            }
        }
        .fullScreenCover(isPresented: Binding(get: { call.state != .idle }, set: { _ in })) {
            CallView()
                .environmentObject(model)
                .environmentObject(call)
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
            ProfileView()
                .tabItem { Label("حسابي", systemImage: "person.crop.circle.fill") }
                .tag(2)
        }
    }
}
