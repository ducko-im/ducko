import AppKit
import DuckoCore
import UserNotifications

/// Posts notifications, and takes back those whose message was read or retracted and those whose file offer is over. It
/// lives for the app's lifetime, since its observation never ends.
///
/// NSObject subclass required for UNUserNotificationCenterDelegate conformance —
/// Apple's notification delegate protocol inherits from NSObjectProtocol.
@MainActor
final class NotificationManager: NSObject, UNUserNotificationCenterDelegate {
    private nonisolated enum UserInfoKey {
        static let chatAddress = "jid"
        static let accountID = "accountID"
    }

    var onNotificationTapped: ((String, UUID?) -> Void)?

    /// UNUserNotificationCenter.current() crashes when running via `swift run`
    /// (no app bundle → bundleProxyForCurrentProcess is nil). Guard with bundle check.
    private let center: UNUserNotificationCenter? = {
        guard Bundle.main.bundleIdentifier != nil else { return nil }
        return UNUserNotificationCenter.current()
    }()

    init(environment: AppEnvironment) {
        super.init()
        center?.delegate = self
        environment.chatService.onMessagesSettled = { [weak self] messages in
            self?.takeBack(messages)
        }
        let transfers = environment.fileTransferService
        Task { [weak self] in
            // The offers of an earlier run ended with it, so the first round takes back theirs.
            for await _ in Observations({ transfers.viewIncomingOffers.map(\.offerID) }) {
                // Read again, since an offer can have come in and been announced since.
                let waiting = Set(transfers.viewIncomingOffers.map(\.offerID))
                self?.takeBack { $0.isOfferOver(waiting: waiting) }
            }
        }
    }

    func requestAuthorization() {
        Task {
            try? await center?.requestAuthorization(options: [.alert, .sound, .badge])
        }
    }

    func post(_ notice: IncomingNotice) {
        let content = UNMutableNotificationContent()
        content.title = notice.senderName
        content.body = notice.body
        content.sound = .default
        var userInfo = notice.subject.userInfo
        userInfo[UserInfoKey.chatAddress] = notice.chatAddress
        if let accountID = notice.accountID {
            userInfo[UserInfoKey.accountID] = accountID.uuidString
        }
        content.userInfo = userInfo

        let request = UNNotificationRequest(identifier: notice.subject.identifier, content: content, trigger: nil)
        center?.add(request)
    }

    /// Bounces the Dock icon once. Does nothing while the app is active.
    func bounceDockIcon() {
        NSApp.requestUserAttention(.informationalRequest)
    }

    // MARK: - UNUserNotificationCenterDelegate

    nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter,
        didReceive response: UNNotificationResponse
    ) async {
        let userInfo = response.notification.request.content.userInfo
        let jid = userInfo[UserInfoKey.chatAddress] as? String
        let accountID = (userInfo[UserInfoKey.accountID] as? String).flatMap(UUID.init(uuidString:))
        await MainActor.run {
            if let jid {
                onNotificationTapped?(jid, accountID)
            }
        }
    }

    nonisolated func userNotificationCenter(
        _: UNUserNotificationCenter,
        willPresent _: UNNotification
    ) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    // MARK: - Private

    private func takeBack(_ messages: SettledMessages) {
        switch messages {
        case let .read(conversationID, later):
            takeBack { $0.isRead(in: conversationID, later: later) }
        case let .retracted(messageID):
            center?.removeDeliveredNotifications(withIdentifiers: [NoticeSubject.identifier(ofMessage: messageID)])
        }
    }

    /// Asks for the notifications at once rather than in a task, so the request goes out before any later notification does.
    private func takeBack(where isOver: @escaping @Sendable (NoticeSubject) -> Bool) {
        guard let center else { return }
        center.getDeliveredNotifications { @Sendable delivered in
            let over = delivered.map(\.request).filter { request in
                NoticeSubject(identifier: request.identifier, userInfo: request.content.userInfo).map(isOver) == true
            }
            guard !over.isEmpty else { return }
            UNUserNotificationCenter.current().removeDeliveredNotifications(withIdentifiers: over.map(\.identifier))
        }
    }
}
