import Foundation
import MiniCPMDuplexCore
import Observation
import SwiftUI

/// Navigation while a reply is streaming: switching conversations or starting a new one first asks
/// 「停止生成并切换？」 (with a "don't ask again" suppression toggle), then stops generation — keeping the
/// partial reply — and performs the navigation. Model switching and unloading stay disabled meanwhile.
@MainActor
@Observable
public final class GenerationSwitchGuard {
    /// `UserDefaults` key; `true` skips the confirmation and stops generation directly.
    public static let skipConfirmationKey = "sidelamp.prefs.skipStopGenerationConfirmation"

    private let store: DuplexSessionStore
    private let defaults: UserDefaults?
    /// Navigation waiting for the user's answer; non-nil presents the confirmation.
    private(set) var pendingAction: (@MainActor () -> Void)?

    public init(store: DuplexSessionStore, defaults: UserDefaults? = .standard) {
        self.store = store
        self.defaults = defaults
    }

    var isConfirming: Bool { pendingAction != nil }

    /// Runs `action` now when idle; otherwise confirms (or, when suppressed, stops directly) first.
    public func perform(_ action: @escaping @MainActor () -> Void) {
        guard store.isGeneratingTurn else {
            action()
            return
        }
        if defaults?.bool(forKey: Self.skipConfirmationKey) == true {
            stopThen(action)
        } else {
            pendingAction = action
        }
    }

    func confirm(suppressFutureConfirmations: Bool) {
        if suppressFutureConfirmations { defaults?.set(true, forKey: Self.skipConfirmationKey) }
        guard let action = pendingAction else { return }
        pendingAction = nil
        stopThen(action)
    }

    func cancel() {
        pendingAction = nil
    }

    private func stopThen(_ action: @escaping @MainActor () -> Void) {
        Task {
            await store.cancelTurnGeneration()
            action()
        }
    }
}

extension EnvironmentValues {
    /// Shared guard for navigation during generation; `nil` (previews) runs navigation directly.
    @Entry public var generationSwitchGuard: GenerationSwitchGuard?
}

extension View {
    /// Presents the stop-and-switch confirmation for `guard` on this window.
    public func generationSwitchConfirmation(_ switchGuard: GenerationSwitchGuard) -> some View {
        modifier(GenerationSwitchConfirmation(switchGuard: switchGuard))
    }
}

private struct GenerationSwitchConfirmation: ViewModifier {
    let switchGuard: GenerationSwitchGuard
    @State private var suppress = false

    func body(content: Content) -> some View {
        content
            .environment(\.generationSwitchGuard, switchGuard)
            .confirmationDialog(
                L("停止生成并切换？"),
                isPresented: Binding(
                    get: { switchGuard.isConfirming },
                    set: { presented in if !presented { switchGuard.cancel() } }
                )
            ) {
                Button(L("停止并切换")) {
                    switchGuard.confirm(suppressFutureConfirmations: suppress)
                    suppress = false
                }
                Button(L("继续生成"), role: .cancel) { switchGuard.cancel() }
            } message: {
                Text(L("已生成的内容会保留。"))
            }
            .dialogSuppressionToggle(LS("不再询问"), isSuppressed: $suppress)
    }
}
