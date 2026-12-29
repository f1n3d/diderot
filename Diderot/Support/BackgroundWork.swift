import UIKit

/// Lets work the user started finish when the app goes to the background, for as long as iOS allows. The background
/// task ends with the work, or in iOS's expiration handler when the time is up: a task still running then ends the app,
/// and with it the work's unsaved part.
enum BackgroundWork {
    @discardableResult
    static func run<Value: Sendable>(_ name: String, _ work: @escaping @MainActor () async -> Value) -> Task<Value, Never> {
        let task = Token()
        task.id = UIApplication.shared.beginBackgroundTask(withName: name) { task.end() }
        return Task {
            defer { task.end() }
            return await work()
        }
    }

    private final class Token {
        var id = UIBackgroundTaskIdentifier.invalid

        func end() {
            guard id != .invalid else { return }
            UIApplication.shared.endBackgroundTask(id)
            id = .invalid
        }
    }

    /// Returns once the app is out of the background: a message shown there would be over before anyone sees it.
    static func untilBack() async {
        while UIApplication.shared.applicationState == .background, !Task.isCancelled {
            try? await Task.sleep(for: .milliseconds(500))
        }
    }
}
