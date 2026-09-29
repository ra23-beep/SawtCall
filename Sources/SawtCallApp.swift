import SwiftUI

@main
struct SawtCallApp: App {
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup {
            RootView()
                .environmentObject(model)
                .environmentObject(model.call)
                .environment(\.layoutDirection, .rightToLeft)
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
                FriendsView()
            }
        }
        .fullScreenCover(isPresented: Binding(get: { call.state != .idle }, set: { _ in })) {
            CallView()
                .environmentObject(call)
                .environment(\.layoutDirection, .rightToLeft)
        }
        .alert(
            model.alert ?? "",
            isPresented: Binding(get: { model.alert != nil }, set: { if !$0 { model.alert = nil } })
        ) {
            Button("تمام", role: .cancel) {}
        }
        .onAppear { model.autoLogin() }
    }
}
