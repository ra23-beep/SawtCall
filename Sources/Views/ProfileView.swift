import SwiftUI
import UIKit

struct ProfileView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var lock: AppLock
    @State private var editingName = false
    @State private var newName = ""
    @State private var showShare = false
    @State private var copied = false
    @State private var confirmLogout = false
    @AppStorage(UIDirection.storageKey) private var direction = UIDirection.auto.rawValue

    private var myID: String { model.currentUser ?? "" }
    private var myName: String { model.myNickname.isEmpty ? myID : model.myNickname }

    var body: some View {
        NavigationView {
            List {
                Section {
                    VStack(spacing: 10) {
                        Avatar(name: myName, size: 92)
                        Text(myName).font(.title2.bold())
                        Text("@\(myID)".ltr).foregroundColor(.secondary)
                    }
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 12)
                    .listRowBackground(Color.clear)
                }

                Section(footer: Text("عطه لربعك عشان يضيفونك.")) {
                    Button {
                        UIPasteboard.general.string = myID
                        copied = true
                        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) { copied = false }
                    } label: {
                        Label(copied ? "تم النسخ ✓" : "نسخ معرّفي", systemImage: "doc.on.doc")
                    }
                    Button { showShare = true } label: {
                        Label("شارك معرّفي", systemImage: "square.and.arrow.up")
                    }
                    Button {
                        newName = model.myNickname
                        editingName = true
                    } label: {
                        Label("تغيير اسمي", systemImage: "pencil")
                    }
                }

                Section(header: Text("المظهر"), footer: Text("لو الكلام أو الأزرار طالعة معكوسة، غيّر الاتجاه من هنا. بعض الأجزاء تتعدّل كامل بعد ما تسكّر التطبيق وتفتحه.")) {
                    Picker(selection: $direction) {
                        ForEach(UIDirection.allCases) { option in
                            Text(option.title).tag(option.rawValue)
                        }
                    } label: {
                        Label("اتجاه الواجهة", systemImage: "arrow.left.arrow.right")
                    }
                    .onChange(of: direction) { _ in UIDirection.applyToUIKit() }
                }

                Section(header: Text("الخصوصية والأمان")) {
                    Toggle(isOn: $lock.enabled) {
                        Label("قفل التطبيق ببصمة الوجه", systemImage: "faceid")
                    }
                    .tint(Theme.green)
                    Label {
                        VStack(alignment: .leading, spacing: 4) {
                            Text("تشفير من طرف لطرف").font(.body.weight(.semibold))
                            Text("الرسائل والصور: مفتاح هوية X25519 خاص فيك ما يطلع من جوالك، وكل رسالة لها مفتاح AES‑256‑GCM جديد. المكالمات: مفتاح جديد لكل مكالمة (AES‑256‑GCM). السيرفر يشوف بيانات مشفّرة بس.")
                                .font(.caption)
                                .foregroundColor(.secondary)
                        }
                    } icon: {
                        Image(systemName: "lock.shield.fill").foregroundColor(Theme.green)
                    }
                    .padding(.vertical, 4)
                }

                Section {
                    Button(role: .destructive) { confirmLogout = true } label: {
                        Label("تسجيل خروج", systemImage: "rectangle.portrait.and.arrow.right")
                    }
                }
            }
            .listStyle(.insetGrouped)
            .navigationTitle("حسابي")
            .sheet(isPresented: $showShare) {
                ShareSheet(items: ["ضيفني في تطبيق صوت، معرّفي: \(myID)"])
            }
            .alert("اسمك", isPresented: $editingName) {
                TextField("اسمك", text: $newName)
                Button("حفظ") { model.setNickname(newName) }
                Button("إلغاء", role: .cancel) {}
            }
            .confirmationDialog("تبي تسجّل خروج؟", isPresented: $confirmLogout, titleVisibility: .visible) {
                Button("تسجيل خروج", role: .destructive) { model.logout() }
            }
        }
        .navigationViewStyle(.stack)
    }
}
