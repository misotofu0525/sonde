import Foundation
import UserNotifications

enum SondeDeepLink: Equatable, Sendable {
    case session(machineQuery: String?, paneID: String)
    case feed
    case nodes

    /// Parses `sonde://` or `collie://` deep links, e.g.:
    /// - `sonde://session?machine=m4&pane=p3`
    /// - `collie://session/<paneId>?machine=<uuid-or-name>`
    /// - `sonde://feed` / `sonde://nodes`
    static func parse(_ url: URL) -> SondeDeepLink? {
        guard let scheme = url.scheme?.lowercased(),
              scheme == "collie" || scheme == "sonde" else { return nil }
        let host = (url.host() ?? "").lowercased()
        let comps = URLComponents(url: url, resolvingAgainstBaseURL: false)
        let query = Dictionary(
            (comps?.queryItems ?? []).compactMap { item in
                item.value.map { (item.name.lowercased(), $0) }
            },
            uniquingKeysWith: { _, latest in latest }
        )

        switch host {
        case "feed":
            return .feed
        case "nodes":
            return .nodes
        case "session", "pane", "agent":
            let pathPane = url.pathComponents.filter { $0 != "/" }.first
            let paneID = (query["pane"] ?? query["pane_id"] ?? query["paneid"] ?? pathPane ?? "")
                .trimmingCharacters(in: .whitespacesAndNewlines)
            guard !paneID.isEmpty else { return nil }
            let machine = (query["machine"] ?? query["node"] ?? query["host"])?
                .trimmingCharacters(in: .whitespacesAndNewlines)
            return .session(machineQuery: (machine?.isEmpty == false) ? machine : nil, paneID: paneID)
        default:
            return nil
        }
    }
}

@MainActor
@Observable
final class NotificationManager: NSObject, UNUserNotificationCenterDelegate {
    static let shared = NotificationManager()

    static let enabledDefaultsKey = "collie.notifications.enabled"
    private static let attentionCategoryID = "SONDE_AGENT_ATTENTION"
    private static let allowActionID = "SONDE_ACTION_ALLOW"
    private static let openActionID = "SONDE_ACTION_OPEN"

    var isEnabled: Bool {
        get { UserDefaults.standard.bool(forKey: Self.enabledDefaultsKey) }
        set {
            UserDefaults.standard.set(newValue, forKey: Self.enabledDefaultsKey)
            if newValue {
                Task { await requestAuthorization() }
            }
        }
    }

    private(set) var authorizationStatus: UNAuthorizationStatus = .notDetermined

    @ObservationIgnored var onOpenSession: ((UUID?, String) -> Void)?
    @ObservationIgnored var onQuickApprove: ((UUID, String) -> Void)?

    private override init() {
        super.init()
        let center = UNUserNotificationCenter.current()
        center.delegate = self
        registerCategories()
        Task { await refreshAuthorizationStatus() }
    }

    private func registerCategories() {
        let allowAction = UNNotificationAction(
            identifier: Self.allowActionID,
            title: "批准执行 (Enter)",
            options: [.authenticationRequired]
        )
        let openAction = UNNotificationAction(
            identifier: Self.openActionID,
            title: "打开会话",
            options: [.foreground]
        )
        let category = UNNotificationCategory(
            identifier: Self.attentionCategoryID,
            actions: [allowAction, openAction],
            intentIdentifiers: [],
            options: []
        )
        UNUserNotificationCenter.current().setNotificationCategories([category])
    }

    func refreshAuthorizationStatus() async {
        let settings = await UNUserNotificationCenter.current().notificationSettings()
        authorizationStatus = settings.authorizationStatus
    }

    @discardableResult
    func requestAuthorization() async -> Bool {
        do {
            let granted = try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge])
            await refreshAuthorizationStatus()
            return granted
        } catch {
            return false
        }
    }

    func notify(transitions: [AgentStatusTransition]) {
        guard isEnabled else { return }
        for item in transitions {
            let content = UNMutableNotificationContent()
            if item.to == .blocked {
                content.title = "需要确认 · \(item.workspaceLabel)"
                content.subtitle = "\(item.machineName) · \(item.agentName)"
                content.body = item.message?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                    ? item.message!
                    : "Agent 正在等待你的输入或权限审批"
                content.categoryIdentifier = Self.attentionCategoryID
                content.interruptionLevel = .timeSensitive
            } else {
                content.title = "任务完成 · \(item.workspaceLabel)"
                content.subtitle = "\(item.machineName) · \(item.agentName)"
                content.body = item.message?.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty == false
                    ? item.message!
                    : "运行已结束，点击查看结果"
            }
            content.sound = .default
            content.userInfo = [
                "machineID": item.machineID.uuidString,
                "paneID": item.paneID,
            ]
            let req = UNNotificationRequest(
                identifier: "sonde-\(item.machineID.uuidString)-\(item.paneID)-\(item.to.rawValue)",
                content: content,
                trigger: nil
            )
            UNUserNotificationCenter.current().add(req)
        }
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
        let info = response.notification.request.content.userInfo
        let machineID = (info["machineID"] as? String).flatMap(UUID.init(uuidString:))
        let paneID = info["paneID"] as? String
        let actionID = response.actionIdentifier

        await MainActor.run {
            guard let paneID else { return }
            if actionID == Self.allowActionID, let machineID {
                self.onQuickApprove?(machineID, paneID)
            } else {
                self.onOpenSession?(machineID, paneID)
            }
        }
    }
}
