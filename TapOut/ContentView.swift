import SwiftUI
import PhotosUI
import UserNotifications

enum TapMode: String, CaseIterable, Identifiable {
    case dinner, study, sleep, onthego
    var id: String { rawValue }

    var label: String {
        switch self {
        case .dinner: return "Dinner"
        case .study: return "Study"
        case .sleep: return "Sleep (Wind-Down)"
        case .onthego: return "On-the-Go"
        }
    }

    var shortLabel: String {
        switch self {
        case .dinner: return "Dinner"
        case .study: return "Study"
        case .sleep: return "Sleep"
        case .onthego: return "On-the-Go"
        }
    }

    var certificatePhrase: String {
        switch self {
        case .dinner: return "dinner"
        case .study: return "study"
        case .sleep: return "before sleep"
        case .onthego: return "staying on-the-go"
        }
    }

    var defaultMinutes: Int {
        switch self {
        case .dinner: return 30
        case .study: return 60
        case .sleep: return 45
        case .onthego: return 30
        }
    }
}

final class TapOutStore: ObservableObject {
    static let milestones = [7, 15, 30, 180, 365, 730, 1825]
    private let defaults = UserDefaults.standard

    @Published var lockUntil: Date? = nil
    @Published var activeMode: TapMode = .dinner
    @Published var remainingSeconds: Int = 0
    @Published var statusMessage: String = "Ready"
    @Published var userName: String = ""
    @Published var userPhotoData: Data? = nil
    @Published var certSheetPayload: CertificatePayload? = nil

    private var timer: Timer?

    struct CertificatePayload: Identifiable {
        let id = UUID()
        let mode: TapMode
        let days: Int
    }

    init() {
        userName = defaults.string(forKey: "cert_user_name") ?? ""
        userPhotoData = defaults.data(forKey: "cert_user_photo")
        if let savedEnd = defaults.object(forKey: "lock_until") as? Date {
            lockUntil = savedEnd
        }
        if let rawMode = defaults.string(forKey: "active_mode"), let mode = TapMode(rawValue: rawMode) {
            activeMode = mode
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { _, _ in }
        syncAllStreaks()
        startTicker()
    }

    func handleIncomingURL(_ url: URL) {
        guard url.scheme?.lowercased() == "tapout",
              url.host?.lowercased() == "lock" else { return }

        if isLockActive {
            statusMessage = "\(activeMode.label) lock is already active"
            return
        }

        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let modeStr = comps?.queryItems?.first(where: { $0.name == "mode" })?.value?.lowercased() ?? "dinner"
        let mode = TapMode(rawValue: modeStr) ?? .dinner
        let mins = Int(comps?.queryItems?.first(where: { $0.name == "minutes" })?.value ?? "") ?? mode.defaultMinutes
        let clampedMins = max(1, min(480, mins))

        let end = Date().addingTimeInterval(TimeInterval(clampedMins * 60))
        activeMode = mode
        lockUntil = end
        defaults.set(end, forKey: "lock_until")
        defaults.set(mode.rawValue, forKey: "active_mode")
        defaults.set(true, forKey: "ping_pending")
        statusMessage = "Locked: \(mode.label)"

        scheduleCompletionNotification(for: mode, in: TimeInterval(clampedMins * 60))
        updateRemaining()
    }

    var isLockActive: Bool {
        guard let end = lockUntil else { return false }
        return end > Date()
    }

    private func scheduleCompletionNotification(for mode: TapMode, in seconds: TimeInterval) {
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: ["tapout_done"])
        guard mode != .sleep else { return }

        let content = UNMutableNotificationContent()
        content.title = "TapOut"
        content.body = "\(mode.label) session complete."
        content.sound = .default

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: max(1, seconds), repeats: false)
        let req = UNNotificationRequest(identifier: "tapout_done", content: content, trigger: trigger)
        center.add(req)
    }

    private func startTicker() {
        timer?.invalidate()
        timer = Timer.scheduledTimer(withTimeInterval: 1.0, repeats: true) { [weak self] _ in
            self?.updateRemaining()
        }
        updateRemaining()
    }

    private func updateRemaining() {
        if let end = lockUntil {
            let diff = Int(ceil(end.timeIntervalSinceNow))
            if diff > 0 {
                remainingSeconds = diff
                statusMessage = "Locked: \(activeMode.label)"
                return
            } else {
                remainingSeconds = 0
                lockUntil = nil
                defaults.removeObject(forKey: "lock_until")
                if defaults.bool(forKey: "ping_pending") {
                    defaults.set(false, forKey: "ping_pending")
                    if let unlocked = recordCompletion(for: activeMode) {
                        certSheetPayload = CertificatePayload(mode: activeMode, days: unlocked)
                    }
                }
                statusMessage = "Ready"
            }
        } else {
            remainingSeconds = 0
        }
    }

    private func todayString(_ date: Date = Date()) -> String {
        let f = DateFormatter()
        f.dateFormat = "yyyy-MM-dd"
        return f.string(from: date)
    }

    func syncAllStreaks() {
        for mode in TapMode.allCases {
            _ = currentStreak(for: mode)
        }
    }

    func currentStreak(for mode: TapMode) -> Int {
        let keyDay = "streak_last_day_\(mode.rawValue)"
        let keyCount = "streak_count_\(mode.rawValue)"
        guard let lastStr = defaults.string(forKey: keyDay) else { return 0 }
        let count = defaults.integer(forKey: keyCount)
        if count == 0 { return 0 }

        let yesterday = Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date()
        if lastStr < todayString(yesterday) {
            defaults.set(0, forKey: keyCount)
            return 0
        }
        return count
    }

    private func recordCompletion(for mode: TapMode) -> Int? {
        let keyDay = "streak_last_day_\(mode.rawValue)"
        let keyCount = "streak_count_\(mode.rawValue)"
        let today = todayString()
        let yesterdayDate = Calendar.current.date(byAdding: .day, value: -1, to: Date()) ?? Date()
        let yesterday = todayString(yesterdayDate)
        let lastStr = defaults.string(forKey: keyDay)
        var streak = currentStreak(for: mode)

        if lastStr == today {
            if streak == 0 { streak = 1 }
        } else if lastStr == yesterday {
            streak += 1
        } else {
            streak = 1
        }

        defaults.set(today, forKey: keyDay)
        defaults.set(streak, forKey: keyCount)

        let unlockedKey = "cert_unlocked_\(mode.rawValue)_\(streak)"
        if Self.milestones.contains(streak) && !defaults.bool(forKey: unlockedKey) {
            defaults.set(true, forKey: unlockedKey)
            return streak
        }
        return nil
    }

    func saveName(_ name: String) {
        userName = name.trimmingCharacters(in: .whitespacesAndNewlines)
        defaults.set(userName, forKey: "cert_user_name")
    }

    func savePhoto(_ data: Data?) {
        userPhotoData = data
        defaults.set(data, forKey: "cert_user_photo")
    }
}

struct ContentView: View {
    @EnvironmentObject var store: TapOutStore

    private var formattedTime: String {
        let m = store.remainingSeconds / 60
        let s = store.remainingSeconds % 60
        return String(format: "%02d:%02d", m, s)
    }

    var body: some View {
        VStack(spacing: 18) {
            Spacer()
            Text("TapOut")
                .font(.largeTitle.bold())
            Text("Offline by choice")
                .font(.subheadline)
                .foregroundStyle(.secondary)

            Text(formattedTime)
                .font(.system(size: 56, weight: .semibold, design: .monospaced))
                .padding(.top, 12)

            Text(store.statusMessage)
                .font(.headline)

            Text(TapMode.allCases.map { "\($0.shortLabel): \(store.currentStreak(for: $0))d" }.joined(separator: " • "))
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
                .padding(.horizontal)

            Spacer()
        }
        .padding()
        .sheet(item: $store.certSheetPayload) { payload in
            CertificateSheetView(mode: payload.mode, days: payload.days)
                .environmentObject(store)
        }
    }
}

struct CertificateSheetView: View {
    @EnvironmentObject var store: TapOutStore
    @Environment(\.dismiss) private var dismiss

    let mode: TapMode
    let days: Int

    @State private var nameDraft: String = ""
    @State private var selectedItem: PhotosPickerItem? = nil

    private var certificateCard: some View {
        VStack(spacing: 16) {
            Text("TapOut")
                .font(.title2.bold())
            Text("Offline by choice")
                .font(.caption)
                .foregroundStyle(.secondary)

            if let data = store.userPhotoData, let uiImage = UIImage(data: data) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFill()
                    .frame(width: 110, height: 110)
                    .clipShape(Circle())
            }

            let displayName = nameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
                ? "TapOut Member"
                : nameDraft.trimmingCharacters(in: .whitespacesAndNewlines)

            Text("This is to certify \(displayName) has completed a \(days)-day streak tapping the card every day for \(mode.certificatePhrase).")
                .multilineTextAlignment(.center)
                .font(.body)
                .padding(.horizontal)
        }
        .padding(24)
        .background(Color(.secondarySystemBackground))
        .cornerRadius(16)
    }

    @MainActor
    private func renderCertificateImage() -> Image? {
        let renderer = ImageRenderer(content: certificateCard)
        renderer.scale = 3.0
        guard let uiImage = renderer.uiImage else { return nil }
        return Image(uiImage: uiImage)
    }

    var body: some View {
        NavigationStack {
            VStack(spacing: 16) {
                certificateCard

                TextField("Your name", text: $nameDraft)
                    .textFieldStyle(.roundedBorder)
                    .padding(.horizontal)

                PhotosPicker(selection: $selectedItem, matching: .images) {
                    Text("Choose Photo")
                }
                .onChange(of: selectedItem) { newItem in
                    Task {
                        if let data = try? await newItem?.loadTransferable(type: Data.self) {
                            store.savePhoto(data)
                        }
                    }
                }

                if let rendered = renderCertificateImage() {
                    ShareLink(
                        item: rendered,
                        preview: SharePreview("TapOut \(days)-Day Streak Certificate", image: rendered)
                    ) {
                        Label("Share Certificate", systemImage: "square.and.arrow.up")
                            .frame(maxWidth: .infinity)
                    }
                    .buttonStyle(.borderedProminent)
                    .padding(.horizontal)
                    .disabled(nameDraft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }

                Spacer()
            }
            .padding(.top)
            .navigationTitle("Streak Certificate")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        store.saveName(nameDraft)
                        dismiss()
                    }
                }
            }
            .onAppear {
                nameDraft = store.userName
            }
        }
    }
}