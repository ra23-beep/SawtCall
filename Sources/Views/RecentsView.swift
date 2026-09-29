import SwiftUI

struct RecentsView: View {
    @EnvironmentObject var model: AppModel
    @EnvironmentObject var call: CallManager
    @State private var confirmClear = false

    var body: some View {
        NavigationView {
            Group {
                if call.history.isEmpty {
                    EmptyStateView(
                        icon: "phone.badge.waveform.fill",
                        title: "ما في مكالمات",
                        message: "مكالماتك الأخيرة بتطلع هنا. روح للأصدقاء واتصل على أحد."
                    )
                    .frame(maxHeight: .infinity)
                    .background(Color(.systemGroupedBackground))
                } else {
                    List {
                        ForEach(call.history) { record in
                            Button { call.startCall(to: record.peerID) } label: {
                                RecentRow(record: record, name: model.displayName(for: record.peerID))
                            }
                            .foregroundColor(.primary)
                        }
                    }
                    .listStyle(.insetGrouped)
                }
            }
            .navigationTitle("المكالمات")
            .toolbar {
                ToolbarItem(placement: .navigationBarTrailing) {
                    Button("مسح") { confirmClear = true }
                        .disabled(call.history.isEmpty)
                }
            }
            .confirmationDialog("تمسح سجل المكالمات؟", isPresented: $confirmClear, titleVisibility: .visible) {
                Button("مسح السجل", role: .destructive) { call.clearHistory() }
            }
            .onAppear { model.loadNicknames(call.history.map(\.peerID)) }
        }
        .navigationViewStyle(.stack)
    }
}

private struct RecentRow: View {
    let record: CallRecord
    let name: String

    private static let formatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "ar")
        f.doesRelativeDateFormatting = true
        f.dateStyle = .short
        f.timeStyle = .short
        return f
    }()

    var body: some View {
        HStack(spacing: 14) {
            Avatar(name: name)
            VStack(alignment: .leading, spacing: 3) {
                Text(name)
                    .font(.body.weight(.semibold))
                    .foregroundColor(isMissed ? .red : .primary)
                HStack(spacing: 5) {
                    Image(systemName: icon).font(.caption2)
                    Text(detail)
                }
                .font(.caption)
                .foregroundColor(.secondary)
            }
            Spacer()
            Text(Self.formatter.string(from: record.date))
                .font(.caption)
                .foregroundColor(.secondary)
            Image(systemName: "phone")
                .foregroundColor(Theme.green)
        }
        .padding(.vertical, 4)
    }

    private var isMissed: Bool { record.status == .missed }

    private var icon: String {
        record.outgoing ? "phone.arrow.up.right" : "phone.arrow.down.left"
    }

    private var detail: String {
        switch record.status {
        case .answered: return (record.outgoing ? "صادرة · " : "واردة · ") + record.duration.callDuration
        case .missed: return "فائتة"
        case .declined: return "رفضتها"
        case .notAnswered: return "ما رد"
        }
    }
}
