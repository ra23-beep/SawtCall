import SwiftUI

struct LoginView: View {
    @EnvironmentObject var model: AppModel
    @State private var appID = ""
    @State private var secret = ""
    @State private var userID = ""

    var body: some View {
        NavigationView {
            Form {
                Section {
                    VStack(spacing: 8) {
                        Image(systemName: "phone.bubble.left.fill")
                            .font(.system(size: 54))
                            .foregroundColor(.green)
                        Text("مكالمات صوتية مشفّرة بينك وبين ربعك")
                            .font(.subheadline)
                            .foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                }

                Section(footer: Text("هذا المعرّف اللي ربعك بيضيفونك فيه. حروف إنجليزية وأرقام بس.")) {
                    TextField("معرّفك (مثال: ahmad_99)", text: $userID)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .environment(\.layoutDirection, .leftToRight)
                }

                if !model.hasBuiltInKeys {
                    Section(
                        header: Text("مفاتيح Tencent Cloud"),
                        footer: Text("من console.trtc.io ← تطبيقك ← SDKAppID و SDKSecretKey. لازم أنت وربعك تستخدمون نفس المفاتيح.")
                    ) {
                        TextField("SDKAppID", text: $appID)
                            .keyboardType(.numberPad)
                            .environment(\.layoutDirection, .leftToRight)
                        SecureField("SecretKey", text: $secret)
                            .environment(\.layoutDirection, .leftToRight)
                    }
                }

                Section {
                    Button {
                        model.login(appID: Int(appID) ?? 0, secret: secret, userID: userID)
                    } label: {
                        HStack {
                            Spacer()
                            if model.isLoading { ProgressView() } else { Text("دخول").bold() }
                            Spacer()
                        }
                    }
                    .disabled(model.isLoading || userID.isEmpty)
                }
            }
            .navigationTitle("صوت")
        }
        .navigationViewStyle(.stack)
        .onAppear {
            if appID.isEmpty, model.savedAppID > 0 { appID = String(model.savedAppID) }
            if secret.isEmpty { secret = model.savedSecret }
            if userID.isEmpty { userID = model.savedUserID }
        }
    }
}
