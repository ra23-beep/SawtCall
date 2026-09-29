import ImSDK_Plus
import SwiftUI

struct FriendsView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var call: CallManager
    @State private var showAdd = false
    @State private var showShare = false
    @State private var search = ""

    private var filtered: [Friend] {
        let q = search.trimmingCharacters(in: .whitespaces)
        guard !q.isEmpty else { return model.friends }
        return model.friends.filter {
            $0.title.localizedCaseInsensitiveContains(q) || $0.id.localizedCaseInsensitiveContains(q)
        }
    }

    var body: some View {
        NavigationView {
            Group {
                if model.friends.isEmpty && model.requests.isEmpty {
                    EmptyStateView(
                        icon: "person.2.wave.2.fill",
                        title: "ما عندك ربع للحين",
                        message: "أضف صديقك بمعرّفه، أو شارك معرّفك معه عشان يضيفك.",
                        buttonTitle: "أضف صديق",
                        action: { showAdd = true }
                    )
                    .frame(maxHeight: .infinity)
                    .background(Color(.systemGroupedBackground))
                } else {
                    list
                }
            }
            .navigationTitle("الأصدقاء")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showAdd = true } label: { Image(systemName: "person.badge.plus") }
                }
                ToolbarItem(placement: .navigationBarLeading) {
                    Button { showShare = true } label: { Image(systemName: "square.and.arrow.up") }
                }
            }
            .sheet(isPresented: $showAdd) {
                AddFriendView().environmentObject(model)
            }
            .sheet(isPresented: $showShare) {
                ShareSheet(items: ["ضيفني في تطبيق صوت، معرّفي: \(model.currentUser ?? "")"])
            }
        }
        .navigationViewStyle(.stack)
    }

    private var list: some View {
        List {
            if !model.requests.isEmpty {
                Section(header: Text("طلبات صداقة جديدة")) {
                    ForEach(model.requests, id: \.self) { request in
                        RequestRow(request: request)
                    }
                }
            }

            Section(header: Text("\(model.friends.count) صديق")) {
                ForEach(filtered) { friend in
                    NavigationLink(destination: model.chatView(for: ChatTarget(isGroup: false, id: friend.id))) {
                    HStack(spacing: 14) {
                        Avatar(name: friend.title)
                        VStack(alignment: .leading, spacing: 3) {
                            Text(friend.title).font(.body.weight(.semibold))
                            Text("@\(friend.id)".ltr).font(.caption).foregroundColor(.secondary)
                        }
                        Spacer()
                        Button { call.startCall(to: friend.id) } label: {
                            Image(systemName: "phone.fill")
                                .font(.system(size: 17, weight: .semibold))
                                .foregroundColor(.white)
                                .frame(width: 40, height: 40)
                                .background(Circle().fill(Theme.gradient))
                        }
                        .buttonStyle(.borderless)
                    }
                    }
                    .padding(.vertical, 4)
                    .swipeActions(edge: .trailing) {
                        Button(role: .destructive) { model.removeFriend(friend.id) } label: {
                            Label("حذف", systemImage: "trash")
                        }
                    }
                }
            }
        }
        .listStyle(.insetGrouped)
        .searchable(text: $search, prompt: "دوّر على صديق")
        .refreshable { model.refreshAll() }
    }
}

private struct RequestRow: View {
    @EnvironmentObject var model: AppModel
    let request: V2TIMFriendApplication

    var body: some View {
        let name = (request.nickName?.isEmpty == false ? request.nickName : request.userID) ?? "?"
        HStack(spacing: 14) {
            Avatar(name: name)
            VStack(alignment: .leading, spacing: 3) {
                Text(name).font(.body.weight(.semibold))
                Text("@\(request.userID ?? "")".ltr).font(.caption).foregroundColor(.secondary)
            }
            Spacer()
            Button { model.refuseRequest(request) } label: {
                Image(systemName: "xmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.red)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Color.red.opacity(0.12)))
            }
            Button { model.acceptRequest(request) } label: {
                Image(systemName: "checkmark")
                    .font(.system(size: 15, weight: .bold))
                    .foregroundColor(.white)
                    .frame(width: 36, height: 36)
                    .background(Circle().fill(Theme.green))
            }
        }
        .buttonStyle(.borderless)
        .padding(.vertical, 4)
    }
}

struct AddFriendView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var friendID = ""
    @State private var sending = false

    var body: some View {
        NavigationView {
            VStack(spacing: 22) {
                Image(systemName: "person.crop.circle.badge.plus")
                    .font(.system(size: 54))
                    .foregroundStyle(Theme.gradient)
                    .padding(.top, 30)
                Text("اكتب معرّف صديقك، ويوصله طلب يقبله.")
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)

                HStack {
                    Text("@").foregroundColor(.secondary)
                    TextField("معرّف صديقك", text: $friendID)
                        .textInputAutocapitalization(.never)
                        .disableAutocorrection(true)
                        .keyboardType(.asciiCapable)
                        .englishInput()
                }
                .padding(16)
                .background(RoundedRectangle(cornerRadius: 14).fill(Color(.secondarySystemGroupedBackground)))

                Button {
                    sending = true
                    model.addFriend(friendID) { ok in
                        sending = false
                        if ok { dismiss() }
                    }
                } label: {
                    HStack(spacing: 8) {
                        if sending { ProgressView().tint(.white) }
                        Text("إرسال الطلب")
                    }
                }
                .buttonStyle(PrimaryButtonStyle())
                .disabled(friendID.isEmpty || sending)
                .opacity(friendID.isEmpty ? 0.6 : 1)

                Spacer()
            }
            .padding(24)
            .background(Color(.systemGroupedBackground).ignoresSafeArea())
            .navigationTitle("إضافة صديق")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("إلغاء") { dismiss() } }
            }
        }
    }
}
