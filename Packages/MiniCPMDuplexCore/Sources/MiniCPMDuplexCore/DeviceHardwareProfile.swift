import Foundation

public enum DevicePowerSource: Sendable, Equatable {
    case acPower
    case battery(percent: Int?)
    case unknown
}

/// Host environment, independent of model budgets and simulated runtime measurements.
public struct DeviceHardwareProfile: Sendable, Equatable {
    public let chipName: String
    public let physicalMemoryBytes: UInt64
    public let acceleratorLabel: String
    public var powerSource: DevicePowerSource

    public init(chipName: String = "本机芯片", physicalMemoryBytes: UInt64 = ProcessInfo.processInfo.physicalMemory,
                acceleratorLabel: String = "加速器未知", powerSource: DevicePowerSource = .unknown) {
        self.chipName = chipName
        self.physicalMemoryBytes = physicalMemoryBytes
        self.acceleratorLabel = acceleratorLabel
        self.powerSource = powerSource
    }

    public func compactDescription(includesUnifiedMemoryLabel: Bool = false, locale: Locale = .current) -> String {
        let gib = Double(physicalMemoryBytes) / Double(UnifiedMemoryEstimator.bytesPerGiB)
        let memory = gib.formatted(.number.locale(locale).precision(.fractionLength(0...2)))
        let memoryUnit = includesUnifiedMemoryLabel ? "GiB 统一内存" : "GiB"
        let power: String = switch powerSource {
        case .acPower: "插电"
        case .battery(let percent?) where (0...100).contains(percent): "电池 \(percent.formatted(.number.locale(locale)))%"
        case .battery: "电池"
        case .unknown: "供电未知"
        }
        return "\(chipName) · \(memory) \(memoryUnit) · \(acceleratorLabel) · \(power)"
    }
}
