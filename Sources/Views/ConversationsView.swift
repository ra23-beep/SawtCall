import SwiftUI

struct ConversationsView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var chat: ChatService
    @State private var showNew = false
    @State private var openTarget: ChatTarget?

    var body: some View {
        NavigationView {
            Group {
                if chat.conversations.isEmpty {
                    EmptyStateView(
                        icon: "bubble.left.and.bubble.right.fill",
                        title: "ما في محادثات",
                        message: "ابدأ محادثة مشفّرة مع صديق أو قروب.",
                        buttonTitle: "محادثة جديدة",
                        action: { showNew = true }
                    )
                    .frame(maxHeight: .infinity)
                    .background(Color(.systemGroupedBackground))
                } else {
                    List {
                        ForEach(chat.conversations) { item in
                            NavigationLink(tag: item.target, selection: $openTarget) {
                                model.chatView(for: item.target)
                            } label: {
                                ConversationRow(item: item)
                            }
                            .swipeActions(edge: .trailing) {
                                Button(role: .destructive) { chat.deleteConversation(item) } label: {
                                    Label("حذف", systemImage: "trash")
                                }
                            }
                        }
                    }
                    .listStyle(.plain)
                    .refreshable { chat.refreshConversations() }
                }
            }
            .background(
                // Opens chats started from "new chat" that aren't in the list yet.
                NavigationLink(
                    destination: Group { if let t = openTarget { model.chatView(for: t) } },
                    isActive: Binding(
                        get: { openTarget != nil && !chat.conversations.contains { $0.target == openTarget } },
                        set: { if !$0 { openTarget = nil } }
                    )
                ) { EmptyView() }
            )
            .navigationTitle("المحادثات")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button { showNew = true } label: { Image(systemName: "square.and.pencil") }
                }
            }
            .sheet(isPresented: $showNew) {
                NewChatView { target in
                    showNew = false
                    DispatchQueue.main.asyncAfter(deadline: .now() + 0.4) { openTarget = target }
                }
                .environmentObject(model)
            }
            .onAppear { chat.refreshConversations() }
        }
        .navigationViewStyle(.stack)
    }
}

private struct ConversationRow: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var chat: ChatService
    let item: ConversationItem

    private var title: String {
        item.target.isGroup
            ? (model.groups.first { $0.id == item.target.id }?.name ?? item.title)
            : model.displayName(for: item.target.id)
    }

    var body: some View {
        HStack(spacing: 14) {
            if item.target.isGroup { GroupAvatar(name: title, size: 52) } else { Avatar(name: title, size: 52) }
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(title).font(.body.weight(.semibold)).lineLimit(1)
                    Spacer()
                    if let date = item.date {
                        Text(date, style: date.isToday ? .time : .date)
                            .font(.caption)
                            .foregroundColor(item.unread > 0 ? Theme.green : .secondary)
                    }
                }
                HStack(spacing: 6) {
                    Image(systemName: "lock.fill").font(.system(size: 9)).foregroundColor(.secondary)
                    Text((item.lastMessageID.flatMap { chat.previews[$0] } ?? "رسالة مشفّرة").bidiSafe)
                        .font(.subheadline)
                        .foregroundColor(.secondary)
                        .lineLimit(1)
                    Spacer()
                    if item.unread > 0 {
                        Text("\(item.unread)")
                            .font(.caption2.bold())
                            .foregroundColor(.white)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Capsule().fill(Theme.green))
                            .transition(.scale)
                    }
                }
            }
        }
        .padding(.vertical, 6)
        .animation(.spring(), value: item.unread)
    }
}

private extension Date {
    var isToday: Bool { Calendar.current.isDateInToday(self) }
}

struct NewChatView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) private var dismiss
    let onPick: (ChatTarget) -> Void

    var body: some View {
        NavigationView {
            List {
                if !model.groups.isEmpty {
                    Section(header: Text("القروبات")) {
                        ForEach(model.groups) { group in
                            Button { onPick(ChatTarget(isGroup: true, id: group.id)) } label: {
                                HStack(spacing: 12) {
                                    GroupAvatar(name: group.name, size: 40)
                                    Text(group.name).foregroundColor(.primary)
                                }
                            }
                        }
                    }
                }
                Section(header: Text("الأصدقاء")) {
                    if model.friends.isEmpty {
                        Text("أضف أصدقاء أول.").foregroundColor(.secondary)
                    }
                    ForEach(model.friends) { friend in
                        Button { onPick(ChatTarget(isGroup: false, id: friend.id)) } label: {
                            HStack(spacing: 12) {
                                Avatar(name: friend.title, size: 40)
                                Text(friend.title).foregroundColor(.primary)
                            }
                        }
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("محادثة جديدة")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("إلغاء") { dismiss() } }
            }
        }
    }
}

struct SafetyNumberView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var chat: ChatService
    @Environment(\.dismiss) private var dismiss
    let peerID: String

    var body: some View {
        NavigationView {
            VStack(spacing: 22) {
                HStack(spacing: -14) {
                    Avatar(name: model.displayName(for: chat.myID), size: 70)
                    Avatar(name: model.displayName(for: peerID), size: 70)
                }
                .padding(.top, 24)
                Text("رقم الأمان مع \(model.displayName(for: peerID))")
                    .font(.headline)

                if let number = chat.keys.safetyNumber(with: peerID) {
                    Text(number)
                        .font(.system(.title3, design: .monospaced).bold())
                        .multilineTextAlignment(.center)
                        .environment(\.layoutDirection, .leftToRight)
                        .padding()
                        .frame(maxWidth: .infinity)
                        .background(RoundedRectangle(cornerRadius: 16).fill(Color(.secondarySystemBackground)))
                } else {
                    Text("صديقك ما فتح النسخة الجديدة للحين.").foregroundColor(.secondary)
                }

                Text("قارن هذا الرقم مع صديقك وجهاً لوجه أو بمكالمة. لو نفس الرقم عند الاثنين، محد يقدر يتجسس على رسايلكم.")
                    .font(.footnote)
                    .foregroundColor(.secondary)
                    .multilineTextAlignment(.center)

                if chat.keyChanges.contains(peerID) {
                    Button("تحقّقت، الرقم مطابق") {
                        chat.acknowledgeKeyChange(peerID)
                        dismiss()
                    }
                    .buttonStyle(PrimaryButtonStyle())
                }
                Spacer()
            }
            .padding(24)
            .navigationTitle("التحقق من الأمان")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("تم") { dismiss() } }
            }
        }
    }
}

extension AppModel {
    func chatView(for target: ChatTarget) -> ChatView {
        ChatView(target: target, service: chat) { [weak self] in
            self?.groups.first { $0.id == target.id }?.members ?? []
        }
    }
}
