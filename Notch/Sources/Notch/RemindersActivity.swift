import AppKit
import Combine
import EventKit
import Foundation

@MainActor
final class RemindersActivity: ObservableObject {
    @Published var enabled = UserDefaults.standard.bool(forKey: "showRemindersActivity") {
        didSet {
            UserDefaults.standard.set(enabled, forKey: "showRemindersActivity")
            if !enabled { dueCount = nil }
            Task { await refresh(requestAccess: enabled) }
        }
    }
    @Published private(set) var dueCount: Int?
    @Published private(set) var message = "Show incomplete reminders due today or overdue."

    private let store = EKEventStore()
    private var refreshing = false

    func refresh(requestAccess: Bool = false) async {
        guard enabled, !refreshing else { return }
        refreshing = true
        defer { refreshing = false }

        if requestAccess && EKEventStore.authorizationStatus(for: .reminder) == .notDetermined {
            do {
                _ = try await store.requestFullAccessToReminders()
            } catch {
                message = "Couldn’t request Reminders access."
                return
            }
        }

        guard enabled else { return }
        guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess else {
            dueCount = nil
            message = "Allow Notch in System Settings → Privacy & Security → Reminders."
            return
        }

        guard let tomorrow = Calendar.current.dateInterval(of: .day, for: .now)?.end else { return }
        let predicate = store.predicateForIncompleteReminders(withDueDateStarting: nil, ending: tomorrow, calendars: nil)
        let count: Int? = await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { @Sendable reminders in
                let count = reminders?.filter { reminder in
                    guard let components = reminder.dueDateComponents else { return false }
                    let calendar = components.calendar ?? Calendar.current
                    return calendar.date(from: components).map { $0 < tomorrow } ?? false
                }.count
                continuation.resume(returning: count)
            }
        }
        guard enabled else { return }
        guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess else {
            dueCount = nil
            message = "Allow Notch in System Settings → Privacy & Security → Reminders."
            return
        }
        dueCount = count
        message = count == nil ? "Reminders are temporarily unavailable." : "Show incomplete reminders due today or overdue."
    }

    static func openApp() {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.reminders") {
            NSWorkspace.shared.open(url)
        }
    }
}
