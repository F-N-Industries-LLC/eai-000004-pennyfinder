import Foundation
import Observation
import UserNotifications

/// "Remind me to check this item" alerts for tracked items.
///
/// These are local notifications: nothing leaves the phone. Each tracked item has at most one
/// pending notification, named after its watch-list ID, so setting a new date replaces the old
/// one. The date itself is kept by `ClearanceTracker.setReminder`; this only schedules the alert.
///
/// Tapping an alert opens the item it is about: the tap sets `tappedItemID`, and the root
/// view (`DetailReminderUpkeep`) shows that item's page and clears it.
@Observable
final class ReminderService: NSObject, UNUserNotificationCenterDelegate {
    /// Whether the app may show notifications.
    enum Access: Sendable {
        /// Not looked up yet.
        case unknown
        /// The user has not been asked.
        case notAsked
        case allowed
        /// The user said no, or notifications are off for the app in Settings.
        case denied
    }

    static let shared = ReminderService()

    private(set) var access: Access = .unknown

    /// The watch-list ID of the item whose reminder the user tapped, until a screen has
    /// opened it (`clearTap`). Set when the app is opened by the tap as well, which is why the
    /// delegate is put in place while the app starts (`activate`, from `ClearanceTracker`).
    private(set) var tappedItemID: String?

    private override init() {
        super.init()
    }

    /// Makes reminders show while the app is open (without a delegate iOS only shows a local
    /// notification when the app is in the background) and has a tap on one delivered here.
    /// Called while the app starts; calling it again does nothing.
    func activate() {
        if center.delegate == nil { center.delegate = self }
    }

    /// The user tapped a reminder: note which item it was for. Dismissing an alert opens nothing.
    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
        withCompletionHandler completionHandler: @escaping () -> Void
    ) {
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier {
            let identifier = response.notification.request.identifier
            Task { @MainActor in self.noteTap(onNotification: identifier) }
        }
        completionHandler()
    }

    /// Records a tap on the alert with this identifier. Anything that is not one of this
    /// service's own alerts is ignored.
    func noteTap(onNotification identifier: String) {
        guard let itemID = Self.itemID(from: identifier) else { return }
        tappedItemID = itemID
    }

    /// The screen that opened the tapped item calls this, so it is opened once.
    func clearTap() {
        tappedItemID = nil
    }

    nonisolated func userNotificationCenter(
        _ center: UNUserNotificationCenter, willPresent notification: UNNotification,
        withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void
    ) {
        completionHandler([.banner, .list, .sound])
    }

    private static let prefix = "track-reminder|"

    /// The identifier of the one notification an item can have pending.
    static func identifier(for itemID: String) -> String {
        prefix + itemID
    }

    /// The watch-list ID an alert's identifier names; nil for any other identifier.
    static func itemID(from identifier: String) -> String? {
        guard identifier.hasPrefix(prefix), identifier.count > prefix.count else { return nil }
        return String(identifier.dropFirst(prefix.count))
    }

    private var center: UNUserNotificationCenter { .current() }

    /// Reads the current permission without asking for it.
    @discardableResult
    func refreshAccess() async -> Access {
        #if DEBUG
        // `PF_REMINDER_DENIED=1` shows the page as it is when notifications are turned off.
        if ProcessInfo.processInfo.environment["PF_REMINDER_DENIED"] != nil {
            access = .denied
            return access
        }
        #endif
        let status = await center.notificationSettings().authorizationStatus
        switch status {
        case .notDetermined: access = .notAsked
        case .denied: access = .denied
        default: access = .allowed
        }
        return access
    }

    /// Schedules the alert for an item, replacing any it already has. Asks for permission the
    /// first time a reminder is set.
    /// - Returns: False when notifications are not allowed or the date has passed; the caller
    ///   still keeps the date, and the page explains that no alert will be sent.
    @discardableResult
    func schedule(itemID: String, title: String, retailer: Retailer, at date: Date) async -> Bool {
        cancel(itemID: itemID)
        guard date > .now else { return false }
        var current = await refreshAccess()
        if current == .notAsked {
            let granted = (try? await center.requestAuthorization(options: [.alert, .sound])) ?? false
            current = granted ? .allowed : .denied
            access = current
        }
        guard current == .allowed else { return false }
        return await add(itemID: itemID, title: title, retailer: retailer, at: date)
    }

    /// Puts back an alert that should be pending but is not, for example after the user turned
    /// notifications on in Settings. Never asks for permission.
    func restore(itemID: String, title: String, retailer: Retailer, at date: Date) async {
        guard date > .now, await refreshAccess() == .allowed else { return }
        let identifier = Self.identifier(for: itemID)
        let pending = await center.pendingNotificationRequests().map(\.identifier)
        guard !pending.contains(identifier) else { return }
        await add(itemID: itemID, title: title, retailer: retailer, at: date)
    }

    /// Removes an item's alert, pending or already delivered. Call when the reminder is cleared
    /// and when tracking stops.
    func cancel(itemID: String) {
        let identifier = Self.identifier(for: itemID)
        center.removePendingNotificationRequests(withIdentifiers: [identifier])
        center.removeDeliveredNotifications(withIdentifiers: [identifier])
    }

    /// Removes alerts for items that are no longer tracked, however tracking was stopped.
    func removeAll(except itemIDs: Set<String>) async {
        let keep = Set(itemIDs.map(Self.identifier(for:)))
        let stale = await center.pendingNotificationRequests().map(\.identifier)
            .filter { $0.hasPrefix(Self.prefix) && !keep.contains($0) }
        if !stale.isEmpty { center.removePendingNotificationRequests(withIdentifiers: stale) }
    }

    @discardableResult
    private func add(itemID: String, title: String, retailer: Retailer, at date: Date) async -> Bool {
        let content = UNMutableNotificationContent()
        content.title = "Time to check an item"
        content.body = "\(title) at \(retailer.shortName). Look at its tag date and price, then scan the package UPC at a register."
        content.sound = .default
        // To the second: a date later in the current minute would otherwise already be past.
        let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date)
        let trigger = UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)
        let request = UNNotificationRequest(identifier: Self.identifier(for: itemID), content: content, trigger: trigger)
        do {
            try await center.add(request)
            return true
        } catch {
            return false
        }
    }
}
