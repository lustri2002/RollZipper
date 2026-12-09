import Foundation

/// Target bitrate for HEVC re-compression (SPEC §7.2, "Balanced" preset).
public enum QualityPreset: String, Codable, CaseIterable {
    case maximum, balanced, maxSavings

    var multiplier: Double {
        switch self {
        case .maximum: return 1.4
        case .balanced: return 1.0
        case .maxSavings: return 0.7
        }
    }
}

public enum BitratePolicy {
    /// Target bitrate in bit/s.
    /// - Parameters:
    ///   - width, height: frame dimensions (orientation does not matter: the short side is used)
    ///   - fps: nominal frame rate
    public static func targetBitrate(width: Int, height: Int, fps: Double, preset: QualityPreset = .balanced) -> Int {
        let short = min(width, height)
        let baseMbps: Double
        switch short {
        case 2000...: baseMbps = 18
        case 1000..<2000: baseMbps = 6.5
        case 700..<1000: baseMbps = 3.5
        default: baseMbps = 1.8
        }
        let fpsFactor = fps > 45 ? 1.4 : 1.0
        return Int(baseMbps * fpsFactor * preset.multiplier * 1_000_000)
    }

    /// Is it worth compressing? Only if the current bitrate exceeds the target by at least 25%.
    public static func isWorthCompressing(currentBitrate: Double, target: Int) -> Bool {
        currentBitrate > Double(target) * 1.25
    }
}
