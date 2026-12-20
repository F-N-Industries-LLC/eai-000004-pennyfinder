import SwiftUI

@main
struct MyApp: App {
    @State private var model = AppModel()

    init() {
        // A tap on a reminder that launches the app is delivered to the notification
        // center's delegate only if one is in place before launch finishes. The tracker
        // also does this when it loads; doing it here first does not depend on that order.
        ReminderService.shared.activate()
    }

    var body: some Scene {
        WindowGroup {
            RootView()
                .environment(model)
        }
    }
}
