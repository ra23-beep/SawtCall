import SwiftUI

struct CallView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var call: CallManager
    @EnvironmentObject var screen: ScreenShareManager
    @State private var pulse = false

    private var name: String { model.displayName(for: call.peerID) }
    private var isRinging: Bool { call.state == .outgoing || call.state == .incoming || call.state == .connecting }

    var body: some View {
        ZStack {
            LinearGradient(
                colors: [Color(red: 0.02, green: 0.12, blue: 0.18), Color(red: 0.01, green: 0.33, blue: 0.32)],
                startPoint: .top, endPoint: .bottom
            )
            .ignoresSafeArea()

            VStack(spacing: 16) {
                encryptionPill
                    .padding(.top, 24)

                Spacer().frame(height: 20)

                ZStack {
                    if isRinging {
                        ForEach(0..<3) { i in
                            Circle()
                                .stroke(Color.white.opacity(0.25), lineWidth: 2)
                                .frame(width: 130, height: 130)
                                .scaleEffect(pulse ? 2.1 : 1)
                                .opacity(pulse ? 0 : 1)
                                .animation(
                                    .easeOut(duration: 2.2).repeatForever(autoreverses: false).delay(Double(i) * 0.7),
                                    value: pulse
                                )
                        }
                    }
                    Avatar(name: name, size: screen.remoteSharer == nil ? 130 : 64)
                        .shadow(color: .black.opacity(0.3), radius: 20, y: 10)
                }
                .frame(height: screen.remoteSharer == nil ? 220 : 90)

                Text(name)
                    .font(.system(size: 32, weight: .bold, design: .rounded))
                if name != call.peerID {
                    Text("@\(call.peerID)".ltr).foregroundColor(.white.opacity(0.6))
                }
                Text(status)
                    .font(.title3.monospacedDigit())
                    .foregroundColor(.white.opacity(0.8))

                if !call.safetyCode.isEmpty {
                    VStack(spacing: 6) {
                        Text("رمز الأمان")
                            .font(.caption)
                            .foregroundColor(.white.opacity(0.7))
                        Text(call.safetyCode)
                            .font(.system(.title2, design: .monospaced).bold())
                            .environment(\.layoutDirection, .leftToRight)
                        Text("لازم يكون نفس الرمز عند الاثنين")
                            .font(.caption2)
                            .foregroundColor(.white.opacity(0.6))
                    }
                    .padding(.vertical, 12)
                    .padding(.horizontal, 22)
                    .background(RoundedRectangle(cornerRadius: 18).fill(Color.white.opacity(0.1)))
                    .padding(.top, 8)
                }

                if call.state == .active, let sharer = screen.remoteSharer {
                    SharedScreenCard(userID: sharer, name: name)
                        .transition(.scale.combined(with: .opacity))
                }
                ScreenShareControl()

                Spacer()
                controls
                    .padding(.bottom, 44)
            }
            .foregroundColor(.white)
            .padding(.horizontal)
        }
        .onAppear { pulse = true }
        .modifier(ScreenSharePresenter(screen: screen, isActive: call.state == .active))
    }

    private var encryptionPill: some View {
        Label("مشفّرة من طرف لطرف", systemImage: "lock.fill")
            .font(.footnote.weight(.semibold))
            .padding(.horizontal, 14)
            .padding(.vertical, 7)
            .background(Capsule().fill(Color.white.opacity(0.12)))
    }

    private var status: String {
        switch call.state {
        case .idle: return ""
        case .outgoing: return "يرن…"
        case .incoming: return "يتصل عليك…"
        case .connecting: return "جاري الربط المشفّر…"
        case .active: return call.duration.callDuration
        case .ended(let reason): return reason
        }
    }

    @ViewBuilder
    private var controls: some View {
        switch call.state {
        case .incoming:
            HStack(spacing: 90) {
                RoundButton(icon: "phone.down.fill", fill: .red, label: "رفض") { call.decline() }
                RoundButton(icon: "phone.fill", fill: Theme.green, label: "رد") { call.accept() }
            }
        case .outgoing, .connecting, .active:
            HStack(spacing: 14) {
                RoundButton(
                    icon: screen.isSharing ? "rectangle.on.rectangle.slash" : "rectangle.on.rectangle",
                    fill: screen.isSharing ? .white : .white.opacity(0.15),
                    iconColor: screen.isSharing ? .red : .white,
                    label: screen.isSharing ? "إيقاف" : "الشاشة"
                ) { screen.tapShare(callActive: call.state == .active) }
                .opacity(screen.remoteSharer != nil ? 0.4 : 1)
                .disabled(screen.remoteSharer != nil)
                RoundButton(
                    icon: call.isMuted ? "mic.slash.fill" : "mic.fill",
                    fill: call.isMuted ? .white : .white.opacity(0.15),
                    iconColor: call.isMuted ? .black : .white,
                    label: call.isMuted ? "مكتوم" : "كتم"
                ) { call.isMuted.toggle() }
                RoundButton(icon: "phone.down.fill", fill: .red, label: "إنهاء") { call.hangUp() }
                RoundButton(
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

private struct RoundButton: View {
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
