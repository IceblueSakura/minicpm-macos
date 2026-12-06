import AppKit
import Foundation
import MiniCPMDuplexCore

/// Manages display-sleep prevention during active live sessions and screen-lock automatic pauses.
@MainActor
final class MacSystemLifecycleMonitor {
    let hardwareProbe = MacDeviceHardwareProbe()
    private weak var store: DuplexSessionStore?
    private var sleepAssertion: NSObjectProtocol?
    private var lastIsActive = false
    var preventDisplaySleep = true {
        didSet { applySleepAssertion() }
    }
    private var workspaceObservers: [NSObjectProtocol] = []
    private var distributedObserver: NSObjectProtocol?

    func startObserving(store: DuplexSessionStore) {
        self.store = store
        syncSleepAssertion(isActive: store.lifecycle == .active)
        guard workspaceObservers.isEmpty else { return }

        let wsCenter = NSWorkspace.shared.notificationCenter
        for name in [NSWorkspace.screensDidSleepNotification, NSWorkspace.sessionDidResignActiveNotification] {
            workspaceObservers.append(wsCenter.addObserver(forName: name, object: nil, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    await self?.store?.pauseForSystemReason(.screenLocked)
                }
            })
        }

        distributedObserver = DistributedNotificationCenter.default().addObserver(
            forName: Notification.Name("com.apple.screenIsLocked"),
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.store?.pauseForSystemReason(.screenLocked)
            }
        }
    }

    func syncSleepAssertion(isActive: Bool) {
        lastIsActive = isActive
        applySleepAssertion()
    }

    private func applySleepAssertion() {
        if lastIsActive && preventDisplaySleep {
            guard sleepAssertion == nil else { return }
            sleepAssertion = ProcessInfo.processInfo.beginActivity(
                options: [.idleDisplaySleepDisabled, .userInitiatedAllowingIdleSystemSleep],
                reason: "MiniCPM Full-Duplex Live Session"
            )
        } else if let assertion = sleepAssertion {
            ProcessInfo.processInfo.endActivity(assertion)
            sleepAssertion = nil
        }
    }

    isolated deinit {
        if let assertion = sleepAssertion {
            ProcessInfo.processInfo.endActivity(assertion)
        }
        let wsCenter = NSWorkspace.shared.notificationCenter
        for observer in workspaceObservers {
            wsCenter.removeObserver(observer)
        }
        if let distributedObserver {
            DistributedNotificationCenter.default().removeObserver(distributedObserver)
        }
    }
}
