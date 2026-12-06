import Testing
@testable import MiniCPMDuplexCore

@Suite("Model quick switch and startup loading")
struct ModelQuickSwitchTests {
    @Test func memoryRulerUsesEffectiveCapacityAndClampsThePhysicalScale() {
        let gib: UInt64 = 1 << 30
        let real = UnifiedMemoryEstimator.assess(profile: ModelCatalog.omni45, deviceMemoryBytes: 32 * gib)
        let simulated = UnifiedMemoryEstimator.assess(profile: ModelCatalog.omni45, deviceMemoryBytes: 32 * gib, simulatedMemoryCapGiB: 16)
        #expect(real.deviceMemoryBytes == 32 * gib)
        #expect(simulated.deviceMemoryBytes == 16 * gib && simulated.breakdown.isSimulatedCap)
        #expect(abs(real.deviceFraction(for: real.safeBudgetBytes) - 0.70) < 0.000_001)
        #expect(abs(simulated.deviceFraction(for: simulated.safeBudgetBytes) - 0.65) < 0.000_001)
        #expect(simulated.deviceFraction(for: 4 * gib) == 0.25)
        #expect(simulated.deviceFraction(for: 40 * gib) == 1)
        let unavailable = UnifiedMemoryEstimator.assess(profile: ModelCatalog.omni45, deviceMemoryBytes: 0)
        #expect(unavailable.deviceFraction(for: gib) == 0)
    }

    @Test func budgetExplanationSeparatesContextFromFixedWeightsAndModelLimit() {
        let tight = UnifiedMemoryEstimator.assess(profile: ModelCatalog.text15B, nCtx: 4_096, deviceMemoryBytes: 16 << 30)
        #expect(tight.constraint == .lowHeadroom)
        let context = UnifiedMemoryEstimator.assess(profile: ModelCatalog.text15B, nCtx: 48_000, deviceMemoryBytes: 16 << 30)
        #expect(context.constraint == .contextExceedsBudget && context.estimatedTotalBytes > context.safeBudgetBytes)
        #expect(context.contextTokensWithinBudget > 0 && context.contextTokensWithinBudget < 48_000)
        let reduced = UnifiedMemoryEstimator.assess(profile: ModelCatalog.text15B, nCtx: context.contextTokensWithinBudget, deviceMemoryBytes: 16 << 30)
        #expect(reduced.estimatedTotalBytes <= reduced.safeBudgetBytes)
        let oneMore = UnifiedMemoryEstimator.assess(profile: ModelCatalog.text15B, nCtx: context.contextTokensWithinBudget + 1, deviceMemoryBytes: 16 << 30)
        #expect(oneMore.constraint == .contextExceedsBudget)

        let fixed = UnifiedMemoryEstimator.assess(profile: ModelCatalog.vision35B, nCtx: 1, deviceMemoryBytes: 16 << 30)
        #expect(fixed.constraint == .fixedMemoryExceedsBudget && fixed.contextTokensWithinBudget == 0)
        let limit = UnifiedMemoryEstimator.assess(profile: ModelCatalog.omni45, nCtx: 9_000, deviceMemoryBytes: 32 << 30)
        #expect(limit.constraint == .modelContextLimit(maxTokens: 8_192) && limit.contextTokensWithinBudget == 8_192)
    }

    @Test func eligibleLocalStartupCanOnlyClaimOneLoad() {
        var gate = ModelLaunchAutoloadGate()
        let first = gate.claim(isSimulation: false, enabled: true, hasSavedDirectory: true, place: .local, bundleState: .unloaded)
        let reopened = gate.claim(isSimulation: false, enabled: true, hasSavedDirectory: true, place: .local, bundleState: .unloaded)
        #expect(first && !reopened)
    }

    enum Blocker: CaseIterable { case simulation, disabled, missingDirectory, remotePlace, alreadyLoading, alreadyLoaded }

    @Test(arguments: Blocker.allCases)
    func ineligibleStartupDoesNotLoadOrRetryWhenReopening(_ blocker: Blocker) {
        var gate = ModelLaunchAutoloadGate()
        let state: ModelBundleState = switch blocker {
        case .alreadyLoaded: .loaded(modelName: "resident", helperFootprintBytes: nil)
        case .alreadyLoading: .loading(stage: "validating", progress: nil)
        default: .unloaded
        }
        let first = gate.claim(isSimulation: blocker == .simulation, enabled: blocker != .disabled,
                               hasSavedDirectory: blocker != .missingDirectory, place: blocker == .remotePlace ? .remote : .local,
                               bundleState: state)
        let reopened = gate.claim(isSimulation: false, enabled: true, hasSavedDirectory: true, place: .local, bundleState: .unloaded)
        #expect(!first && !reopened)
    }
}
