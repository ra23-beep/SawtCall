import SwiftUI

struct GroupCallView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var call: GroupCallManager
    @EnvironmentObject var screen: ScreenShareManager

    private let columns = [GridItem(.adaptive(minimum: 96), spacing: 18)]

    /// Me first, then everyone in the room.
    private var people: [String] {
        call.state == .incoming ? [] : [call.myID] + call.participants
    }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.07, green: 0.05, blue: 0.2), Color(red: 0.02, green: 0.3, blue: 0.33)],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(spacing: 14) {
                Label("مكالمة جماعية مشفّرة", systemImage: "lock.fill")
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 7)
                    .background(Capsule().fill(Color.white.opacity(0.12)))
                    .padding(.top, 24)

                GroupAvatar(name: call.groupName, size: call.state == .incoming ? 120 : 64)
                    .padding(.top, 8)
                Text(call.groupName)
                    .font(.system(size: 28, weight: .bold, design: .rounded))
                Text(status)
                    .font(.title3.monospacedDigit())
                    .foregroundColor(.white.opacity(0.8))

                if let sharer = screen.remoteSharer, call.state == .active || call.state == .outgoing {
                    SharedScreenCard(userID: sharer, name: model.displayName(for: sharer))
                        .padding(.horizontal)
                }
                ScreenShareControl()

                if !people.isEmpty {
                    ScrollView {
                        LazyVGrid(columns: columns, spacing: 18) {
                            ForEach(people, id: \.self) { id in
                                participant(id)
                            }
                        }
                        .padding(.horizontal)
                        .padding(.top, 8)
                    }
                } else {
                    Spacer()
                }

                if !call.safetyCode.isEmpty {
                    HStack(spacing: 8) {
                        Text("رمز الأمان").font(.caption).foregroundColor(.white.opacity(0.7))
                        Text(call.safetyCode)
                            .font(.system(.headline, design: .monospaced))
                            .environment(\.layoutDirection, .leftToRight)
                    }
                    .padding(.vertical, 8)
                    .padding(.horizontal, 16)
                    .background(Capsule().fill(Color.white.opacity(0.1)))
                }

                controls
                    .padding(.top, 8)
                    .padding(.bottom, 40)
            }
            .foregroundColor(.white)
        }
        .modifier(ScreenSharePresenter(screen: screen, isActive: call.state == .active))
    }

    private func participant(_ id: String) -> some View {
        let isMe = id == call.myID
        let talking = call.speaking.contains(id) && !(isMe && call.isMuted)
        let name = isMe ? "أنت" : model.displayName(for: id)
        return VStack(spacing: 8) {
            Avatar(name: isMe ? model.displayName(for: id) : name, size: 76)
                .overlay(Circle().stroke(Theme.green, lineWidth: talking ? 4 : 0).padding(-5))
                .animation(.easeInOut(duration: 0.2), value: talking)
            HStack(spacing: 4) {
                if isMe && call.isMuted {
                    Image(systemName: "mic.slash.fill").font(.caption2)
                }
                Text(name).font(.caption).lineLimit(1)
            }
        }
    }

    private var status: String {
        switch call.state {
        case .idle: return ""
        case .incoming: return "\(model.displayName(for: call.inviter)) يدعوك"
        case .outgoing: return "يرن على الأعضاء…"
        case .connecting: return "جاري الربط المشفّر…"
        case .active: return "\(call.participants.count + 1) بالمكالمة · \(call.duration.callDuration)"
        case .ended(let reason): return reason
        }
    }

    @ViewBuilder
    private var controls: some View {
        switch call.state {
        case .incoming:
            HStack(spacing: 90) {
                CircleButton(icon: "phone.down.fill", fill: .red, label: "رفض") { call.decline() }
                CircleButton(icon: "phone.fill", fill: Theme.green, label: "انضم") { call.accept() }
            }
        case .outgoing, .connecting, .active:
            HStack(spacing: 14) {
                CircleButton(
                    icon: screen.isSharing ? "rectangle.on.rectangle.slash" : "rectangle.on.rectangle",
                    fill: screen.isSharing ? .white : .white.opacity(0.15),
                    iconColor: screen.isSharing ? .red : .white,
                    label: screen.isSharing ? "إيقاف" : "الشاشة"
                ) { screen.tapShare(callActive: call.state == .active) }
                .opacity(screen.remoteSharer != nil ? 0.4 : 1)
                .disabled(screen.remoteSharer != nil)
                CircleButton(
                    icon: call.isMuted ? "mic.slash.fill" : "mic.fill",
                    fill: call.isMuted ? .white : .white.opacity(0.15),
                    iconColor: call.isMuted ? .black : .white,
                    label: call.isMuted ? "مكتوم" : "كتم"
                ) { call.isMuted.toggle() }
                CircleButton(icon: "phone.down.fill", fill: .red, label: "خروج") { call.hangUp() }
                CircleButton(
                    icon: call.isSpeaker ? "speaker.wave.3.fill" : "speaker.fill",
                    fill: call.isSpeaker ? .white : .white.opacity(0.15),
                    iconColor: call.isSpeaker ? .black : .white,
                    label: "سبيكر"
                ) { call.isSpeaker.toggle() }
            }
        default:
            EmptyView()
        }
    }
}

struct CircleButton: View {
    let icon: String
    let fill: Color
    var iconColor: Color = .white
    let label: String
    let action: () -> Void

    var body: some View {
        VStack(spacing: 8) {
            Button(action: action) {
                Image(systemName: icon)
                    .font(.system(size: 26, weight: .semibold))
                    .foregroundColor(iconColor)
                    .frame(width: 68, height: 68)
                    .background(Circle().fill(fill))
            }
            Text(label).font(.caption)
        }
    }
}
