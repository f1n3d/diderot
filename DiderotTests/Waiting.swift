import Foundation

/// Waits until `condition` holds, checking it every `interval`: true as soon as it does, false once `timeout` has passed
/// without it. For what a test can't await (a view's layout, a callback, work the app starts on its own), in place of a
/// fixed sleep: a slow machine (GitHub's runners) makes it wait longer instead of failing. The default minute is for
/// waits that end when all is well; a test that wants something not to happen in a while passes its own `timeout`.
@discardableResult
func until(timeout: Duration = .seconds(60), every interval: Duration = .milliseconds(20),
                       isolation: isolated (any Actor)? = #isolation, _ condition: () async -> Bool) async -> Bool {
    let deadline = ContinuousClock.now + timeout
    while ContinuousClock.now < deadline {
        if await condition() { return true }
        // A test past its time limit is cancelled: the sleep then throws at once, so stop instead of spinning.
        do { try await Task.sleep(for: interval) } catch { break }
    }
    return await condition()
}
