/// A process-lifetime decision, not a setting. Reopening a window cannot start another load.
public struct ModelLaunchAutoloadGate: Sendable {
    private var evaluated = false

    public init() {}

    public mutating func claim(isSimulation: Bool, enabled: Bool, hasSavedDirectory: Bool,
                               place: RunPlace, bundleState: ModelBundleState) -> Bool {
        guard !evaluated else { return false }
        evaluated = true
        guard !isSimulation, enabled, hasSavedDirectory, place == .local, case .unloaded = bundleState else { return false }
        return true
    }
}
