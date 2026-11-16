import Foundation

struct ThermalPolicy {
    static func instantaneousSeverity(
        cpu: Double?,
        thresholds: AlertThresholds
    ) -> AlertSeverity {
        if cpu.map({ $0 >= thresholds.cpuCritical }) ?? false {
            return .critical
        }
        if cpu.map({ $0 >= thresholds.cpuWarning }) ?? false {
            return .warning
        }
        return .normal
    }

    static func isRecovered(
        cpu: Double?,
        from severity: AlertSeverity,
        thresholds: AlertThresholds
    ) -> Bool {
        switch severity {
        case .normal:
            return true
        case .warning:
            return cpu.map { $0 < thresholds.cpuWarning - thresholds.hysteresis } ?? true
        case .critical:
            return cpu.map { $0 < thresholds.cpuCritical - thresholds.hysteresis } ?? true
        }
    }
}

extension ThermalPolicy {
    static func freshReading(_ value: Double?, sampledAt: Date?, now: Date = Date(), maximumAge: TimeInterval = 6) -> Double? {
        guard let value, value.isFinite, let sampledAt,
              now.timeIntervalSince(sampledAt) >= 0,
              now.timeIntervalSince(sampledAt) <= maximumAge else { return nil }
        return value
    }
}
