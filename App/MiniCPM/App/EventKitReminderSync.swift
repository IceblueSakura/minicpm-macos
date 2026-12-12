import EventKit
import Foundation
import MiniCPMDuplexCore
import OSLog
import UserNotifications

/// Bridges Sidelamp's hybrid two-tier reminder engine with:
/// 1. Apple Reminders (`EventKit` / `EKEventStore`) strictly for `.durableRecurring` items.
///    Track 1 `.shortContextual` timers are NEVER written to Apple Reminders.
/// 2. Local `UNUserNotificationCenter` notifications with non-sensitive lock-screen-safe copy (`I8`),
///    Focus-respecting delivery, `I9` cancellation cleanup, and `I8`-gated tap routing.
@MainActor
final class EventKitReminderSync: SystemReminderSyncing {
    enum SyncError: LocalizedError, Sendable {
        case shortContextualNotSynced
        case syncDisabled
        case missingUsageDescription
        case authorizationDenied
        case noDefaultReminderCalendar

        var errorDescription: String? {
            switch self {
            case .shortContextualNotSynced:
                AppLS("短时语境提醒仅保留在本机，不会同步到 Apple 提醒事项。")
            case .syncDisabled:
                AppLS("已关闭 Apple 提醒事项同步。")
            case .missingUsageDescription:
                AppLS("当前运行环境缺少提醒事项权限说明，已保留本机提醒。")
            case .authorizationDenied:
                AppLS("未获得 Apple 提醒事项访问权限，提醒将仅在本机生效。")
            case .noDefaultReminderCalendar:
                AppLS("未找到可用的默认提醒事项列表，请先在「提醒事项」应用中配置列表。")
            }
        }
    }

    nonisolated static let reminderIDUserInfoKey = "sidelamp.reminderID"
    private nonisolated static let notificationIDPrefix = "sidelamp.reminder."
    private static let logger = Logger(subsystem: "Sidelamp", category: "EventKitReminderSync")

    private var eventStore: EKEventStore?
    private weak var boundStore: DuplexSessionStore?
    private var notificationDelegate: ReminderNotificationDelegate?
    private var scheduledFireDates: [UUID: Date] = [:]
    private var onOpenMainWindow: (@MainActor () -> Void)?
    private var onRequireUnlock: (@MainActor (UUID) -> Void)?

    /// Safe environment check: `UNUserNotificationCenter.current()` throws an Objective-C exception
    /// if called from a bare executable or headless unit test without a `.app` bundle.
    static var supportsUserNotifications: Bool {
        Bundle.main.bundleURL.pathExtension == "app" && Bundle.main.bundleIdentifier != nil
    }

    /// Safe environment check before calling `requestFullAccessToReminders()` so headless or unsigned
    /// environments without Info.plist usage descriptions degrade cleanly without crashing TCC.
    static var supportsEventKitPrompt: Bool {
        Bundle.main.bundleURL.pathExtension == "app" &&
            Bundle.main.object(forInfoDictionaryKey: "NSRemindersFullAccessUsageDescription") != nil
    }

    /// Read-only authorization status check (never triggers a system permission prompt).
    static func currentRemindersAuthorizationStatus() -> EKAuthorizationStatus {
        EKEventStore.authorizationStatus(for: .reminder)
    }

    init() {}

    /// Connects notification tap handling and sync-preference checks to the live `DuplexSessionStore`.
    func attach(
        store: DuplexSessionStore,
        onOpenMainWindow: @escaping @MainActor () -> Void,
        onRequireUnlock: (@MainActor (UUID) -> Void)? = nil
    ) {
        boundStore = store
        self.onOpenMainWindow = onOpenMainWindow
        self.onRequireUnlock = onRequireUnlock
        installNotificationDelegateIfPossible()
        reconcileLocalNotifications(items: store.reminders.items)
        sweepOrphanedPendingNotifications(activeItems: store.reminders.items)
    }

    private func sweepOrphanedPendingNotifications(activeItems: [ReminderItem]) {
        guard Self.supportsUserNotifications else { return }
        let activeIdentifiers = Set(
            activeItems
                .filter { $0.status == .pending || $0.status == .snoozed }
                .map { Self.notificationIdentifier(for: $0.id) }
        )
        let center = UNUserNotificationCenter.current()
        Task { @MainActor in
            let pending = await center.pendingNotificationRequests()
            let staleIDs = pending
                .map(\.identifier)
                .filter { $0.hasPrefix(Self.notificationIDPrefix) && !activeIdentifiers.contains($0) }
            if !staleIDs.isEmpty {
                center.removePendingNotificationRequests(withIdentifiers: staleIDs)
                center.removeDeliveredNotifications(withIdentifiers: staleIDs)
            }
        }
    }

    // MARK: - SystemReminderSyncing (EventKit — Strictly `.durableRecurring` Only)

    func upsertSystemReminder(_ item: ReminderItem) async throws -> String {
        // Hard boundary: Track 1 `.shortContextual` timers NEVER sync to Apple Reminders.
        guard item.tier == .durableRecurring else {
            throw SyncError.shortContextualNotSynced
        }
        if let boundStore, !boundStore.reminders.syncDurableToAppleReminders {
            throw SyncError.syncDisabled
        }

        let ekStore = try await authorizedEventStore(allowPrompt: true)
        let reminder: EKReminder
        if let existingID = item.externalSystemID,
           let existing = ekStore.calendarItem(withIdentifier: existingID) as? EKReminder {
            reminder = existing
        } else {
            guard let defaultCalendar = ekStore.defaultCalendarForNewReminders() else {
                throw SyncError.noDefaultReminderCalendar
            }
            reminder = EKReminder(eventStore: ekStore)
            reminder.calendar = defaultCalendar
        }

        reminder.title = item.title
        // Keep Apple Reminders notes concise and avoid copying arbitrary sensitive snippets.
        reminder.notes = item.recurrence.isRecurring ? AppLS("由 Sidelamp 同步的周期提醒") : AppLS("由 Sidelamp 同步的提醒")

        let calendar = Calendar.current
        reminder.dueDateComponents = calendar.dateComponents(
            [.year, .month, .day, .hour, .minute, .second],
            from: item.fireAt
        )
        if let existingAlarms = reminder.alarms {
            for alarm in existingAlarms {
                reminder.removeAlarm(alarm)
            }
        }
        reminder.addAlarm(EKAlarm(absoluteDate: item.fireAt))

        if let existingRules = reminder.recurrenceRules {
            for rule in existingRules {
                reminder.removeRecurrenceRule(rule)
            }
        }
        if let recurrenceRule = makeRecurrenceRule(for: item.recurrence) {
            reminder.addRecurrenceRule(recurrenceRule)
        }

        reminder.isCompleted = (item.status == .completed)
        reminder.completionDate = item.completedAt

        try ekStore.save(reminder, commit: true)
        return reminder.calendarItemIdentifier
    }

    func completeSystemReminder(externalID: String) async throws {
        guard !externalID.isEmpty else { return }
        guard Self.currentRemindersAuthorizationStatus() == .fullAccess else { return }
        let ekStore = resolveEventStore()
        guard let reminder = ekStore.calendarItem(withIdentifier: externalID) as? EKReminder else { return }
        reminder.isCompleted = true
        reminder.completionDate = .now
        try ekStore.save(reminder, commit: true)
    }

    func removeSystemReminder(externalID: String) async throws {
        guard !externalID.isEmpty else { return }
        // Never pop a TCC prompt merely to delete a cancelled/cleaned-up reminder.
        guard Self.currentRemindersAuthorizationStatus() == .fullAccess else { return }
        let ekStore = resolveEventStore()
        guard let reminder = ekStore.calendarItem(withIdentifier: externalID) as? EKReminder else { return }
        try ekStore.remove(reminder, commit: true)
    }

    // MARK: - Local UNUserNotificationCenter Delivery (I5 / I8 / I9)

    /// Reconciles pending local notifications with the store's reminder list:
    /// schedules active pending/snoozed items with non-sensitive bodies, and cancels completed/cancelled/removed items.
    func reconcileLocalNotifications(items: [ReminderItem], now: Date = .now) {
        guard Self.supportsUserNotifications else { return }
        let center = UNUserNotificationCenter.current()

        var desiredActive: [UUID: ReminderItem] = [:]
        var toCancelIdentifiers: [String] = []

        for item in items {
            if (item.status == .pending || item.status == .snoozed) && item.fireAt > now {
                desiredActive[item.id] = item
            } else if scheduledFireDates.removeValue(forKey: item.id) != nil || !item.status.isActive {
                toCancelIdentifiers.append(Self.notificationIdentifier(for: item.id))
            }
        }

        for existingID in Array(scheduledFireDates.keys) where desiredActive[existingID] == nil {
            scheduledFireDates.removeValue(forKey: existingID)
            toCancelIdentifiers.append(Self.notificationIdentifier(for: existingID))
        }

        if !toCancelIdentifiers.isEmpty {
            center.removePendingNotificationRequests(withIdentifiers: toCancelIdentifiers)
            center.removeDeliveredNotifications(withIdentifiers: toCancelIdentifiers)
        }

        let itemsToSchedule = desiredActive.values.filter { item in
            guard let previousFireAt = scheduledFireDates[item.id] else { return true }
            return abs(previousFireAt.timeIntervalSince(item.fireAt)) >= 1.0
        }
        guard !itemsToSchedule.isEmpty else { return }

        for item in itemsToSchedule {
            scheduledFireDates[item.id] = item.fireAt
        }

        let snapshots = itemsToSchedule.map { (id: $0.id, fireAt: $0.fireAt) }
        Task { @MainActor [weak self] in
            guard let self else { return }
            let authorized = await self.ensureNotificationAuthorization(center: center)
            guard authorized else {
                for entry in snapshots where self.scheduledFireDates[entry.id] == entry.fireAt {
                    self.scheduledFireDates.removeValue(forKey: entry.id)
                }
                return
            }
            for entry in snapshots {
                guard self.scheduledFireDates[entry.id] == entry.fireAt else { continue }
                let delay = entry.fireAt.timeIntervalSinceNow
                guard delay > 0 else {
                    self.scheduledFireDates.removeValue(forKey: entry.id)
                    continue
                }
                let request = Self.makeLocalNotificationRequest(reminderID: entry.id, delaySeconds: max(1, delay))
                do {
                    try await center.add(request)
                } catch {
                    if self.scheduledFireDates[entry.id] == entry.fireAt {
                        self.scheduledFireDates.removeValue(forKey: entry.id)
                    }
                    Self.logger.warning("Failed to schedule local reminder notification: \(error.localizedDescription, privacy: .public)")
                }
            }
        }
    }

    /// Removes a specific local notification immediately (e.g. on cancellation or `I9` topic deletion).
    func cancelLocalNotification(reminderID: UUID) {
        scheduledFireDates.removeValue(forKey: reminderID)
        guard Self.supportsUserNotifications else { return }
        let identifier = Self.notificationIdentifier(for: reminderID)
        let center = UNUserNotificationCenter.current()
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
    }

    // MARK: - Private Helpers

    private func resolveEventStore() -> EKEventStore {
        if let eventStore { return eventStore }
        let created = EKEventStore()
        eventStore = created
        return created
    }

    private func authorizedEventStore(allowPrompt: Bool) async throws -> EKEventStore {
        let status = Self.currentRemindersAuthorizationStatus()
        switch status {
        case .fullAccess:
            return resolveEventStore()
        case .notDetermined:
            guard allowPrompt else { throw SyncError.authorizationDenied }
            guard Self.supportsEventKitPrompt else { throw SyncError.missingUsageDescription }
            let store = resolveEventStore()
            let granted = try await store.requestFullAccessToReminders()
            guard granted else { throw SyncError.authorizationDenied }
            return store
        case .denied, .restricted, .writeOnly:
            throw SyncError.authorizationDenied
        @unknown default:
            throw SyncError.authorizationDenied
        }
    }

    /// Maps Core `ReminderRecurrence` to `EKRecurrenceRule`.
    /// Note: EventKit only supports day-or-longer recurrence frequencies; sub-day `.interval` reminders
    /// advance their next occurrence via `ReminderStore.completeReminder` and re-upsert cleanly.
    private func makeRecurrenceRule(for recurrence: ReminderRecurrence) -> EKRecurrenceRule? {
        switch recurrence {
        case .once:
            return nil
        case .daily:
            return EKRecurrenceRule(recurrenceWith: .daily, interval: 1, end: nil)
        case .weekly(let weekday, _, _):
            let clamped = min(7, max(1, weekday))
            let dayOfWeek = EKWeekday(rawValue: clamped).map { [EKRecurrenceDayOfWeek($0)] }
            return EKRecurrenceRule(
                recurrenceWith: .weekly,
                interval: 1,
                daysOfTheWeek: dayOfWeek,
                daysOfTheMonth: nil,
                monthsOfTheYear: nil,
                weeksOfTheYear: nil,
                daysOfTheYear: nil,
                setPositions: nil,
                end: nil
            )
        case .interval(let seconds):
            guard seconds.isFinite, seconds >= 86_400 else { return nil }
            let days = max(1, Int((seconds / 86_400).rounded()))
            if days % 7 == 0 {
                return EKRecurrenceRule(recurrenceWith: .weekly, interval: max(1, days / 7), end: nil)
            }
            return EKRecurrenceRule(recurrenceWith: .daily, interval: days, end: nil)
        }
    }

    private func installNotificationDelegateIfPossible() {
        guard Self.supportsUserNotifications, notificationDelegate == nil else { return }
        let delegate = ReminderNotificationDelegate { [weak self] reminderID in
            await self?.handleNotificationTap(reminderID: reminderID)
        }
        notificationDelegate = delegate
        UNUserNotificationCenter.current().delegate = delegate
    }

    private func handleNotificationTap(reminderID: UUID) {
        guard let store = boundStore else { return }
        let decision = store.handleReminderNotificationTap(reminderID: reminderID)
        switch decision {
        case .openConversation(_, let targetConversationID):
            if let targetConversationID {
                try? store.selectConversation(targetConversationID)
            } else {
                try? store.selectAmbientStream()
            }
            onOpenMainWindow?()
        case .requireUnlockFirst(let id, _):
            // I8: Do not navigate or expose conversation content until unlocked.
            onRequireUnlock?(id)
            onOpenMainWindow?()
        case .ignoredNotFound:
            break
        }
    }

    private func ensureNotificationAuthorization(center: UNUserNotificationCenter) async -> Bool {
        let settings = await center.notificationSettings()
        switch settings.authorizationStatus {
        case .authorized, .provisional:
            return true
        case .notDetermined:
            do {
                return try await center.requestAuthorization(options: [.alert, .sound])
            } catch {
                Self.logger.warning("Notification authorization request failed: \(error.localizedDescription, privacy: .public)")
                return false
            }
        case .denied:
            return false
        @unknown default:
            return false
        }
    }

    private static func notificationIdentifier(for id: UUID) -> String {
        notificationIDPrefix + id.uuidString
    }

    private static func makeLocalNotificationRequest(reminderID: UUID, delaySeconds: TimeInterval) -> UNNotificationRequest {
        let content = UNMutableNotificationContent()
        // I8: Strictly non-sensitive body so locked screens never leak conversation or reminder details.
        content.title = AppLS("Sidelamp 提醒")
        content.body = AppLS("有一条预约提醒已到点，点击查看或处理。")
        content.sound = .default
        content.interruptionLevel = .active
        content.userInfo = [reminderIDUserInfoKey: reminderID.uuidString]

        let trigger = UNTimeIntervalNotificationTrigger(timeInterval: delaySeconds, repeats: false)
        return UNNotificationRequest(
            identifier: notificationIdentifier(for: reminderID),
            content: content,
            trigger: trigger
        )
    }
}

private final class ReminderNotificationDelegate: NSObject, UNUserNotificationCenterDelegate, @unchecked Sendable {
    private nonisolated let onTap: @Sendable (UUID) async -> Void

    nonisolated init(onTap: @escaping @Sendable (UUID) async -> Void) {
        self.onTap = onTap
        super.init()
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        willPresent notification: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let rawID = response.notification.request.content.userInfo[EventKitReminderSync.reminderIDUserInfoKey] as? String
        guard let rawID, let reminderID = UUID(uuidString: rawID) else { return }
        await onTap(reminderID)
    }
}
