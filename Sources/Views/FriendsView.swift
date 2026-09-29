import SwiftUI

struct FriendsView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var call: CallManager
    @State private var showAdd = false

    var body: some View {
        NavigationView {
            List {
                if !model.requests.isEmpty {
                    Section(header: Text("طلبات الصداقة")) {
                        ForEach(model.requests, id: \.self) { request in
                            HStack {
                                Avatar(name: request.userID ?? "?")
                                Text(request.userID ?? "")
                                Spacer()
                                Button { model.refuseRequest(request) } label: {
                                    Image(systemName: "xmark.circle.fill").font(.title2).foregroundColor(.red)
                                }
                                Button { model.acceptRequest(request) } label: {
                                    Image(systemName: "checkmark.circle.fill").font(.title2).foregroundColor(.green)
                                }
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                }

                Section(header: Text("الأصدقاء")) {
                    if model.friends.isEmpty {
                        Text("ما عندك ربع للحين. اضغط + وأضف صديقك بمعرّفه.")
                            .foregroundColor(.secondary)
                    }
                    ForEach(model.friends) { friend in
                        HStack {
                            Avatar(name: friend.title)
                            VStack(alignment: .leading) {
                                Text(friend.title).font(.headline)
                                if friend.title != friend.id {
                                    Text(friend.id).font(.caption).foregroundColor(.secondary)
                                }
                            }
                            Spacer()
                            Button { call.startCall(to: friend.id) } label: {
                                Image(systemName: "phone.fill")
                                    .foregroundColor(.white)
                                    .padding(10)
                                    .background(Circle().fill(Color.green))
                            }
                            .buttonStyle(.borderless)
                        }
                    }
                    .onDelete { offsets in
                        offsets.map { model.friends[$0].id }.forEach(model.removeFriend)
                    }
                }
            }
            .navigationTitle("صوت")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showAdd = true } label: { Image(systemName: "person.badge.plus") }
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    Menu {
                        Text("معرّفك: \(model.currentUser ?? "")")
                        Button {
                            UIPasteboard.general.string = model.currentUser
                        } label: { Label("نسخ معرّفي", systemImage: "doc.on.doc") }
                        Button(role: .destructive) { model.logout() } label: {
                            Label("تسجيل خروج", systemImage: "rectangle.portrait.and.arrow.right")
                        }
                    } label: {
                        Image(systemName: "person.crop.circle")
                    }
                }
            }
            .refreshable { model.refreshAll() }
            .sheet(isPresented: $showAdd) {
                AddFriendView()
                    .environmentObject(model)
                    .environment(\.layoutDirection, .rightToLeft)
            }
        }
        .navigationViewStyle(.stack)
    }
}

struct AddFriendView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var friendID = ""
    @State private var sending = false

    var body: some View {
        NavigationView {
            Form {
                Section(footer: Text("اطلب من صديقك معرّفه (يلقاه من أيقونة الحساب فوق). بيوصله طلب ولازم يقبله.")) {
                    TextField("معرّف صديقك", text: $friendID)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .environment(\.layoutDirection, .leftToRight)
                }
                Button {
                    sending = true
                    model.addFriend(friendID) { ok in
                        sending = false
                        if ok { dismiss() }
                    }
                } label: {
                    HStack {
                        Spacer()
                        if sending { ProgressView() } else { Text("إرسال طلب صداقة").bold() }
                        Spacer()
                    }
                }
                .disabled(friendID.isEmpty || sending)
            }
            .navigationTitle("إضافة صديق")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("إلغاء") { dismiss() } }
            }
        }
    }
}

struct Avatar: View {
    let name: String
    var size: CGFloat = 40

    var body: some View {
        Text(String(name.prefix(1)).uppercased())
            .font(.system(size: size * 0.45, weight: .bold))
            .foregroundColor(.white)
            .frame(width: size, height: size)
            .background(Circle().fill(color))
    }

    private var color: Color {
        let palette: [Color] = [.blue, .purple, .orange, .pink, .teal, .indigo, .green]
        let sum = name.unicodeScalars.reduce(0) { $0 + Int($1.value) }
        return palette[sum % palette.count]
    }
}
