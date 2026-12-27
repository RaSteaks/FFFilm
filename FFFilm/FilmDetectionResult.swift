#if os(macOS)
import Foundation
import simd

nonisolated enum FilmEdgeEvidence: String, Codable, Sendable {
    case reliable, needsRefinement, insufficient
    /// A transport estimate inside indistinguishable base/image pixels must not be tightened.
    case inferred
}

nonisolated struct FilmDetectedGap: Equatable, Sendable {
    /// Along-strip coordinates, normalized to the oriented source.
    var start: Double
    var end: Double
    var color: SIMD3<Double>
    var corroborated = false
    var inferred = false
    // Weak measured transitions may still be protected. A purely predicted
    // boundary has zero quality and cannot establish the base or pitch.
    var quality = 1.0
    var slope = 0.0
    var center: Double { (start + end) / 2 }
}

/// Evidence scores are relative support, not calibrated probabilities. A strong
/// fit elsewhere must never hide one unsupported edge in the review workflow.
nonisolated struct FilmDetectionConfidence: Codable, Equatable, Sendable {
    var base: Double
    var separation: Double
    var geometry: Double
    var edges: [FilmCropEdge: Double]

    var weakBase: Bool { base < 0.5 }
    var weakSeparation: Bool { separation < 0.55 }
    var weakGeometry: Bool { geometry < 0.5 }
    func weakEdge(_ edge: FilmCropEdge) -> Bool { (edges[edge] ?? 0) < 0.6 }
    var needsReview: Bool {
        weakBase || weakSeparation || weakGeometry || FilmCropEdge.allCases.contains(where: weakEdge)
    }
}

nonisolated struct FilmFrameCandidate: Codable, Equatable, Sendable {
    var slot: FilmRect
    var crop: FilmRect
    var base: SIMD3<Double>
    var edges: [FilmCropEdge: FilmEdgeEvidence]
    var scannerEdges: Set<FilmCropEdge> = []
    /// Inner limit supported by independent rays across the strip, not a crop target.
    var scannerLimits: [FilmCropEdge: Double] = [:]
    // Optional for existing .fffilm and .ffbatch documents.
    var confidence: FilmDetectionConfidence?
    var generatedName: String?
}

nonisolated struct FilmDetectionResult: Equatable, Sendable {
    var gaps: [FilmDetectedGap] = []
    /// Gap-center intervals describe transport pitch, not the trimmed image size.
    var splitFrames: [FilmRect] = []
    var candidates: [FilmFrameCandidate] = []
    var scannerBackground: SIMD3<Double>?
    var marginColor: SIMD3<Double>?
    var tolerance = 6.0
    var rails: FilmRailEvidence?
}

/// Paired stable margins in the preview. The encoded gradient is used only
/// to classify preview pixels. Source precision samples use their actual color.
nonisolated struct FilmRailEvidence: Equatable, Sendable {
    let fraction: Double
    let first: SIMD3<Double>
    let last: SIMD3<Double>
    let gradient: SIMD3<Double>

    init?(fraction: Double, first: SIMD3<Double>, last: SIMD3<Double>, tolerance: Double) {
        let change = last - first
        if simd_length(change) > tolerance * sqrt(3) {
            // A brightness falloff is plausible only for two rails of the same
            // hue. A dark holder on one side and orange base on the other fails.
            let dim = min(first.max(), last.max())
            guard dim > 16, max(first.max(), last.max()) <= dim * 1.5,
                  simd_distance(first / first.max(), last / last.max()) < 0.08 else { return nil }
            gradient = change / (1 - 2 * fraction)
        } else { gradient = .zero }
        self.fraction = fraction
        self.first = first
        self.last = last
    }
}

nonisolated struct FilmPerformance: Sendable {
    nonisolated enum Stage: String, Sendable {
        case preview, pixels, coarseDetection, boundaries, regionRead, sourceDecode, segmentConversion, refinement, export
    }
    nonisolated struct Measurement: Sendable {
        var stage: Stage
        var milliseconds: Double
    }
    private(set) var measurements: [Measurement] = []

    mutating func record(_ stage: Stage, since start: ContinuousClock.Instant) {
        let elapsed = start.duration(to: .now).components
        measurements.append(Measurement(stage: stage,
            milliseconds: Double(elapsed.seconds) * 1000 + Double(elapsed.attoseconds) / 1e15))
        // Session-local diagnostics contain no source paths or image data and stay bounded.
        if measurements.count > 512 { measurements.removeFirst(measurements.count - 512) }
    }
}
#endif
