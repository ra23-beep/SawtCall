import SwiftUI

struct GroupsView: View {
    @EnvironmentObject var model: AppModel
    @State private var showCreate = false

    var body: some View {
        NavigationView {
            Group {
                if model.groups.isEmpty {
                    EmptyStateView(
                        icon: "person.3.fill",
                        title: "ما عندك قروبات",
                        message: "سوّ قروب مع ربعك وكلّموا بعض كلكم بمكالمة وحدة مشفّرة.",
                        buttonTitle: "قروب جديد",
                        action: { showCreate = true }
                    )
                    .frame(maxHeight: .infinity)
                    .background(Color(.systemGroupedBackground))
                } else {
                    List {
                        ForEach(model.groups) { group in
                            NavigationLink(destination: model.chatView(for: ChatTarget(isGroup: true, id: group.id))) {
                                GroupRow(group: group)
                            }
                        }
                    }
                    .listStyle(.insetGrouped)
                    .refreshable { model.refreshGroups() }
                }
            }
            .navigationTitle("القروبات")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showCreate = true } label: { Image(systemName: "plus.circle.fill") }
                }
            }
            .sheet(isPresented: $showCreate) {
                CreateGroupView().environmentObject(model)
            }
            .onAppear { model.refreshGroups() }
        }
        .navigationViewStyle(.stack)
    }
}

private struct GroupRow: View {
    @EnvironmentObject var model: AppModel
    let group: ChatGroup

    var body: some View {
        HStack(spacing: 14) {
            GroupAvatar(name: group.name)
            VStack(alignment: .leading, spacing: 3) {
                Text(group.name).font(.body.weight(.semibold))
                Text("\(group.members.count) أعضاء")
                    .font(.caption)
                    .foregroundColor(.secondary)
            }
            Spacer()
            Button { model.startGroupCall(group) } label: {
                Image(systemName: "phone.fill")
                    .font(.system(size: 17, weight: .semibold))
                    .foregroundColor(.white)
                    .frame(width: 40, height: 40)
                    .background(Circle().fill(Theme.gradient))
            }
            .buttonStyle(.borderless)
        }
        .padding(.vertical, 4)
    }
}

struct GroupAvatar: View {
    let name: String
    var size: CGFloat = 44

    var body: some View {
        Image(systemName: "person.3.fill")
            .font(.system(size: size * 0.34, weight: .semibold))
            .foregroundColor(.white)
            .frame(width: size, height: size)
            .background(Circle().fill(LinearGradient(colors: [.purple, .indigo], startPoint: .topLeading, endPoint: .bottomTrailing)))
    }
}

struct GroupDetailView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let groupID: String
    @State private var showAdd = false
    @State private var confirmLeave = false

    private var group: ChatGroup? { model.groups.first { $0.id == groupID } }

    var body: some View {
        if let group {
            List {
                Section {
                    VStack(spacing: 12) {
                        GroupAvatar(name: group.name, size: 84)
                        Text(group.name).font(.title2.bold())
                        Button { model.startGroupCall(group) } label: {
                            Label("مكالمة جماعية", systemImage: "phone.fill")
                        }
                        .buttonStyle(PrimaryButtonStyle())
                        .padding(.horizontal, 30)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 8)
                    .listRowBackground(Color.clear)
                }

                Section(header: Text("\(group.members.count) أعضاء")) {
                    ForEach(group.members, id: \.self) { id in
                        HStack(spacing: 12) {
                            Avatar(name: model.displayName(for: id), size: 36)
                            Text(id == model.currentUser ? "أنت" : model.displayName(for: id))
                            Spacer()
                            if id == group.owner {
                                Text("المسؤول").font(.caption).foregroundColor(.secondary)
                            }
                        }
                    }
                    Button { showAdd = true } label: {
                        Label("إضافة أعضاء", systemImage: "person.badge.plus")
                    }
                }

                Section {
                    Button(role: .destructive) { confirmLeave = true } label: {
                        Label(group.owner == model.currentUser ? "حذف القروب" : "الخروج من القروب",
                              systemImage: "rectangle.portrait.and.arrow.right")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(group.name)
            .navigationBarTitleDisplayMode(.inline)
            .onAppear { model.refreshMembers(of: group.id) }
            .sheet(isPresented: $showAdd) {
                FriendPicker(title: "إضافة أعضاء", exclude: Set(group.members)) { ids in
                    model.addMembers(ids, to: group)
                }
                .environmentObject(model)
            }
            .confirmationDialog(
                group.owner == model.currentUser ? "تحذف القروب للكل؟" : "تطلع من القروب؟",
                isPresented: $confirmLeave, titleVisibility: .visible
            ) {
                Button("تأكيد", role: .destructive) {
                    model.leaveGroup(group)
                    dismiss()
                }
            }
        } else {
            Text("القروب ما عاد موجود").foregroundColor(.secondary)
        }
    }
}

struct CreateGroupView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    @State private var name = ""
    @State private var selected: Set<String> = []
    @State private var creating = false

    var body: some View {
        NavigationView {
            List {
                Section(header: Text("اسم القروب")) {
                    TextField("مثال: الشباب", text: $name)
                }
                Section(header: Text("اختار الأعضاء (\(selected.count))")) {
                    if model.friends.isEmpty {
                        Text("أضف أصدقاء أول عشان تحطهم في قروب.").foregroundColor(.secondary)
                    }
                    ForEach(model.friends) { friend in
                        SelectRow(friend: friend, isOn: selected.contains(friend.id)) {
                            if selected.contains(friend.id) { selected.remove(friend.id) } else { selected.insert(friend.id) }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("قروب جديد")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("إلغاء") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    if creating {
                        ProgressView()
                    } else {
                        Button("إنشاء") {
                            creating = true
                            model.createGroup(name: name, members: Array(selected)) { ok in
                                creating = false
                                if ok { dismiss() }
                            }
                        }
                        .disabled(name.trimmingCharacters(in: .whitespaces).isEmpty || selected.isEmpty)
                    }
                }
            }
        }
    }
}

struct FriendPicker: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let title: String
    let exclude: Set<String>
    let onDone: ([String]) -> Void
    @State private var selected: Set<String> = []

    private var candidates: [Friend] { model.friends.filter { !exclude.contains($0.id) } }

    var body: some View {
        NavigationView {
            List {
                if candidates.isEmpty {
                    Text("كل أصدقائك موجودين في القروب.").foregroundColor(.secondary)
                }
                ForEach(candidates) { friend in
                    SelectRow(friend: friend, isOn: selected.contains(friend.id)) {
                        if selected.contains(friend.id) { selected.remove(friend.id) } else { selected.insert(friend.id) }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("إلغاء") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("إضافة") {
                        onDone(Array(selected))
                        dismiss()
                    }
                    .disabled(selected.isEmpty)
                }
            }
        }
    }
}

private struct SelectRow: View {
    let friend: Friend
    let isOn: Bool
    let toggle: () -> Void

    var body: some View {
        Button(action: toggle) {
            HStack(spacing: 12) {
                Avatar(name: friend.title, size: 38)
                VStack(alignment: .leading, spacing: 2) {
                    Text(friend.title).foregroundColor(.primary)
                    Text("@\(friend.id)".ltr).font(.caption).foregroundColor(.secondary)
                }
                Spacer()
                Image(systemName: isOn ? "checkmark.circle.fill" : "circle")
                    .font(.title3)
                    .foregroundColor(isOn ? Theme.green : .secondary)
            }
        }
    }
}
