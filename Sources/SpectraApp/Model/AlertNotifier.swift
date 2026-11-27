import Foundation
import SpectraCore
import UserNotifications

/// Delivers alert events as macOS notifications.
///
/// Authorisation is requested once, lazily, the first time an alert actually fires rather
/// than at launch, because asking for notification permission before the user has created a
/// single rule is the kind of prompt people reflexively decline.
///
/// Failure is not fatal: an unsigned or unbundled build cannot register with
/// `UNUserNotificationCenter`, so the alert still lands in Spectra's own list either way.
@MainActor
final class AlertNotifier {
    private var authorisationRequested = false
    private var isAuthorised = false
    private(set) var lastFailure: String?

    func post(_ event: AlertEvent) {
        guard event.kind == .triggered else { return }
        requestAuthorisationIfNeeded { [weak self] granted in
            guard granted, let self else { return }
            let content = UNMutableNotificationContent()
            content.title = event.metric.displayName
            content.body = event.message
            content.sound = nil  // A monitoring alert should not make noise by default.

            let request = UNNotificationRequest(
                identifier: event.id.uuidString, content: content, trigger: nil
            )
            UNUserNotificationCenter.current().add(request) { error in
                guard let error else { return }
                Task { @MainActor in self.lastFailure = error.localizedDescription }
            }
        }
    }

    private func requestAuthorisationIfNeeded(_ completion: @escaping (Bool) -> Void) {
        if authorisationRequested {
            completion(isAuthorised)
            return
        }
        authorisationRequested = true

        // Touching UNUserNotificationCenter without a bundle identifier throws, which is
        // why this is guarded rather than assumed to work.
        guard Bundle.main.bundleIdentifier != nil else {
            lastFailure = "Notifications need a bundled build of Spectra."
            completion(false)
            return
        }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert]) {
            [weak self] granted, error in
            Task { @MainActor in
                self?.isAuthorised = granted
                if let error { self?.lastFailure = error.localizedDescription }
                completion(granted)
            }
        }
    }
}
