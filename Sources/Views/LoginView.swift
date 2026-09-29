import SwiftUI

struct LoginView: View {
    @EnvironmentObject var model: AppModel
    @State private var nickname = ""
    @State private var userID = ""
    @State private var appID = ""
    @State private var secret = ""

    var body: some View {
        ScrollView {
            VStack(spacing: 28) {
                header

                VStack(spacing: 14) {
                    field(icon: "person.fill", title: "اسمك", hint: "الاسم اللي يشوفه ربعك") {
                        TextField("مثال: أحمد", text: $nickname)
                    }
                    field(icon: "at", title: "المعرّف", hint: "ربعك يضيفونك فيه — حروف إنجليزية وأرقام") {
                        TextField("مثال: ahmad_99", text: $userID)
                            .textInputAutocapitalization(.never)
                            .disableAutocorrection(true)
                            .keyboardType(.asciiCapable)
                            .englishInput()
                    }

                    if model.needsAppID {
                        field(icon: "number", title: "SDKAppID", hint: "من لوحة Tencent RTC") {
                            TextField("1600000000", text: $appID).keyboardType(.numberPad).englishInput()
                        }
                    }
                    if model.needsSecret {
                        field(icon: "key.fill", title: "SDKSecretKey", hint: "نفس المفتاح عندك وعند ربعك") {
                            SecureField("المفتاح السري", text: $secret).englishInput()
                        }
                    }
                }

                Button {
                    let id = Int(appID) ?? model.savedAppID
                    model.login(appID: id, secret: secret.isEmpty ? model.savedSecret : secret,
                                userID: userID, nickname: nickname)
                } label: {
                    HStack(spacing: 8) {
                        if model.isLoading { ProgressView().tint(.white) }
                        Text("ابدأ")
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(model.isLoading || userID.isEmpty)
                .opacity(userID.isEmpty ? 0.6 : 1)

                Label("مكالماتك مشفّرة من طرف لطرف", systemImage: "lock.shield.fill")
                    .font(.footnote)
                    .foregroundColor(.secondary)
            }
            .padding(24)
        }
        .background(Color(.systemGroupedBackground).ignoresSafeArea())
        .onAppear {
            if nickname.isEmpty { nickname = model.savedNickname }
            if userID.isEmpty { userID = model.savedUserID }
            if appID.isEmpty, model.savedAppID > 0 { appID = String(model.savedAppID) }
        }
    }

    private var header: some View {
        VStack(spacing: 12) {
            Image(systemName: "waveform")
                .font(.system(size: 46, weight: .bold))
                .foregroundColor(.white)
                .frame(width: 104, height: 104)
                .background(RoundedRectangle(cornerRadius: 28).fill(Theme.gradient))
                .shadow(color: Theme.green.opacity(0.4), radius: 16, y: 8)
            Text("صوت").font(.largeTitle.bold())
            Text("كلّم ربعك بصوت واضح ومشفّر")
                .foregroundColor(.secondary)
        }
        .padding(.top, 40)
    }

    private func field<Content: View>(icon: String, title: String, hint: String,
                                      @ViewBuilder content: () -> Content) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 12) {
                Image(systemName: icon)
                    .foregroundColor(Theme.green)
                    .frame(width: 22)
                VStack(alignment: .leading, spacing: 2) {
                    Text(title).font(.caption).foregroundColor(.secondary)
                    content()
                }
            }
            .padding(14)
            .background(RoundedRectangle(cornerRadius: 14).fill(Color(.secondarySystemGroupedBackground)))
            Text(hint)
                .font(.caption2)
                .foregroundColor(.secondary)
                .padding(.horizontal, 6)
        }
    }
}
