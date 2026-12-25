import Foundation
import UserNotifications
import TaskBoardCore

@MainActor
final class NotificationManager {
    static let shared = NotificationManager()
    private var isBundledApp: Bool { Bundle.main.bundleURL.pathExtension == "app" }

    func requestAuthorization(completion: @escaping @MainActor (Bool) -> Void) {
        guard isBundledApp else { return completion(false) }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) { granted, _ in
            DispatchQueue.main.async { completion(granted) }
        }
    }

    func notifyTaskTransition(task: WatchedTask, previousState: TaskState?, newState: TaskState, config: NotificationConfig) {
        guard isBundledApp, config.enabled, previousState == .waiting || previousState == .running,
              (newState == .completed && config.taskCompleted) || (newState == .failed && config.taskFailed) else { return }
        post("任务\(newState.label)", task.name)
    }

    func notifyGPUAvailable(serverLabel: String, previousFreeCount: Int?, newFreeCount: Int, totalCount: Int, config: NotificationConfig) {
        guard isBundledApp, config.enabled, config.gpuAvailable, previousFreeCount == 0, newFreeCount > 0 else { return }
        post("GPU 可用", "\(serverLabel) · \(newFreeCount)/\(totalCount) 空闲")
    }

    private func post(_ title: String, _ body: String) {
        guard isBundledApp else { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        UNUserNotificationCenter.current().add(.init(identifier: UUID().uuidString, content: content, trigger: nil))
    }
}
