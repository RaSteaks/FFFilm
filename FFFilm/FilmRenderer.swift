#if os(macOS)
import CoreImage
import CryptoKit
import ImageIO
import UniformTypeIdentifiers
import simd

/// All decoding and rendering runs off the main actor. Only immutable snapshots cross this boundary.
/// Error messages read the saved language instead of accessing the observable UI preference.
actor FilmRenderer {
    // Empty windows, queued scans and metadata probes don't need a GPU context.
    private var renderContext: CIContext?
    private var context: CIContext {
        if let renderContext { return renderContext }
        let created = NegativePixels.context()
        renderContext = created
        return created
    }
    private var source: CIImage?
    private var preview: CIImage?
    private var basePreview: CGImage?
    // The editor can evict all bitmaps and still reuse coarse analysis. Match
    // every input to layout and detection, including the actual color-managed
    // pixels. A file path or the sampled source identity alone is insufficient.
    private struct AnalysisKey: Equatable {
        let sourceSize: CGSize
        let physicalSize: CGSize?
        let previewSize: CGSize
        let pixels: SHA256.Digest
    }
    private var analysis: (key: AnalysisKey, layout: FilmLayout, result: FilmDetectionResult)?
    private var detectionPixels: (pixels: [UInt8], width: Int, height: Int)?
    // Cache the automatic evidence separately. Clearing an incompatible manual
    // sample restores the original segmentation without decoding the tiles again.
    private var stripEvidence: (format: FilmFormat?, result: FilmDetectionResult, samples: [FilmBaseSample])?
    private var sourcePixels: NegativeFilePixels?
    private var sourceOrientation: Int32 = 1
    private var preparedSource = false
    private var refinedDetection: (options: FilmDetectionOptions, result: FilmDetectionResult)?
    private(set) var sourceIdentifier = UUID()
    private(set) var performance = FilmPerformance()
    // Retain one display tier only; thumbnails/detection keep using the bounded base preview.
    private var displayCache: (project: FilmProject, frame: FilmFrame?, limit: CGFloat, image: CGImage)?
    private var accessURL: URL?
    private var hasAccess = false

    struct SourceInfo: Sendable {
        let width: Int, height: Int, depth: Int
        let hasProfile: Bool
        let isFFF: Bool
        let profileName: String
        let layout: FilmLayout
    }

    struct ScanProbe: Sendable {
        let hasProfile: Bool
    }

    /// Read only image-directory metadata before asking for an untagged scan's input profile.
    func identity(_ url: URL, width: Int, height: Int) throws -> FilmSourceIdentity {
        let access = url.startAccessingSecurityScopedResource()
        defer { if access { url.stopAccessingSecurityScopedResource() } }
        return try FilmSourceIdentity.read(url, width: width, height: height)
    }

    func probe(_ url: URL) throws -> ScanProbe {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let imageSource = try Self.openImageSource(url)
        let (_, properties) = try Self.largestImage(in: imageSource)
        return ScanProbe(hasProfile: properties[kCGImagePropertyProfileName as String] != nil)
    }

    private static func openImageSource(_ url: URL) throws -> CGImageSource {
        guard let imageSource = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceTypeIdentifierHint: UTType.tiff.identifier] as CFDictionary) else {
            throw FilmFailure(message: filmText("无法读取扫描文件。", "Cannot read the scan file.", language: AppLanguage.initial()))
        }
        return imageSource
    }

    /// FFF files can expose several IFDs, including a small embedded preview.
    private static func largestImage(in imageSource: CGImageSource) throws -> (Int, [String: Any]) {
        guard CGImageSourceGetCount(imageSource) > 0 else {
            throw FilmFailure(message: filmText("无法读取扫描文件。", "Cannot read the scan file.", language: AppLanguage.initial()))
        }
        var bestIndex = 0, bestArea = 0
        var bestProperties: [String: Any] = [:]
        for index in 0..<CGImageSourceGetCount(imageSource) {
            let properties = CGImageSourceCopyPropertiesAtIndex(imageSource, index, nil) as? [String: Any] ?? [:]
            let width = properties[kCGImagePropertyPixelWidth as String] as? Int ?? 0
            let height = properties[kCGImagePropertyPixelHeight as String] as? Int ?? 0
            let (area, overflow) = width.multipliedReportingOverflow(by: height)
            if !overflow && area > bestArea { bestIndex = index; bestArea = area; bestProperties = properties }
        }
        return (bestIndex, bestProperties)
    }

    func load(_ url: URL, inputSpace: String, inputProfile: Data? = nil) throws -> SourceInfo {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        let imageSource = try Self.openImageSource(url)
        let (bestIndex, properties) = try Self.largestImage(in: imageSource)
        // Give users a supported recovery format instead of requesting developer samples.
        guard let cg = CGImageSourceCreateImageAtIndex(imageSource, bestIndex, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            throw FilmFailure(message: filmText("无法读取完整扫描图像，请从扫描软件导出 16 位 RGB TIFF 后重试。", "Cannot read the full scan. Export a 16-bit RGB TIFF from your scanning software and try again.", language: AppLanguage.initial()))
        }
        let isFFF = url.pathExtension.lowercased() == "fff"
        // ImageIO accepting a file is insufficient: reject preview-only and non-RGB RAW decoding.
        if isFFF && (cg.bitsPerComponent < 16 || cg.colorSpace?.model != .rgb) {
            throw FilmFailure(message: filmText("无法从此 FFF 读取完整的 16 位 RGB 图像，请改用 16 位 RGB TIFF。", "This FFF cannot be read as a full 16-bit RGB image. Use a 16-bit RGB TIFF instead.", language: AppLanguage.initial()))
        }
        let profiled = properties[kCGImagePropertyProfileName as String] != nil
        // Embedded profiles describe the actual stored pixels and take precedence over
        // a fallback assignment. A generic RGB color space alone is not proof of an ICC.
        let space: CGColorSpace
        if profiled, let embedded = cg.colorSpace {
            space = embedded
        } else if let inputProfile {
            guard let custom = CGColorSpace(iccData: inputProfile as CFData), custom.model == .rgb else {
                throw FilmFailure(message: filmText("输入 ICC 必须是有效的 RGB 配置文件。", "The input ICC must be a valid RGB profile.", language: AppLanguage.initial()))
            }
            space = custom
        } else {
            guard ["sRGB", "Adobe RGB", "Linear sRGB", "Display P3"].contains(inputSpace) else {
                throw FilmFailure(message: filmText("缺少有效的输入色彩配置。", "A valid input color profile is required.", language: AppLanguage.initial()))
            }
            space = Self.colorSpace(inputSpace)
        }
        let decoded = CIImage(cgImage: cg, options: [.colorSpace: space])
            .oriented(forExifOrientation: Int32(properties[kCGImagePropertyOrientation as String] as? Int ?? 1))
        let oriented = decoded.transformed(by: CGAffineTransform(translationX: -decoded.extent.minX, y: -decoded.extent.minY))
        // ImageIO samples the selected full-size IFD, retaining its 16-bit RGB data.
        // Never use an FFF container's separate low-resolution preview IFD.
        let previewStart = ContinuousClock.now
        let maxDimension = max(cg.width, cg.height)
        let factor = maxDimension >= 14_400 ? 8 : maxDimension >= 7_200 ? 4 : maxDimension >= 3_600 ? 2 : 1
        let previewSource: CGImage
        if factor > 1,
           let sampled = CGImageSourceCreateImageAtIndex(imageSource, bestIndex,
                [kCGImageSourceShouldCache: false, kCGImageSourceSubsampleFactor: factor] as CFDictionary),
           sampled.bitsPerComponent == cg.bitsPerComponent,
           sampled.width >= max(1, cg.width / factor - 1),
           sampled.height >= max(1, cg.height / factor - 1),
           sampled.colorSpace?.model == .rgb {
            previewSource = sampled
        } else { previewSource = cg }
        let previewDecoded = CIImage(cgImage: previewSource, options: [.colorSpace: space])
            .oriented(forExifOrientation: Int32(properties[kCGImagePropertyOrientation as String] as? Int ?? 1))
        let normalized = previewDecoded.transformed(by: CGAffineTransform(translationX: -previewDecoded.extent.minX, y: -previewDecoded.extent.minY))
        let scale = min(1, 1800 / max(normalized.extent.width, normalized.extent.height))
        let scaled = normalized.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        let previewSpace = CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!
        guard let materialized = context.createCGImage(scaled, from: scaled.extent, format: .RGBAh, colorSpace: previewSpace) else {
            throw FilmFailure(message: filmText("预览渲染失败。", "Preview rendering failed.", language: AppLanguage.initial()))
        }
        // Commit only after decoding succeeds; later edits now read bounded preview pixels.
        if hasAccess { accessURL?.stopAccessingSecurityScopedResource() }
        accessURL = url
        hasAccess = url.startAccessingSecurityScopedResource()
        source = oriented
        sourceOrientation = Int32(properties[kCGImagePropertyOrientation as String] as? Int ?? 1)
        sourcePixels = NegativeFilePixels(cg: cg, space: space, orientation: sourceOrientation)
        preparedSource = false
        stripEvidence = nil
        refinedDetection = nil
        sourceIdentifier = UUID()
        performance = FilmPerformance()
        performance.record(.preview, since: previewStart)
        displayCache = nil
        basePreview = materialized
        preview = CIImage(cgImage: materialized, options: [.colorSpace: previewSpace])
        // Classify from the bounded, oriented preview; no full-resolution analysis copy.
        let (pixels, width, height) = previewPixels()
        detectionPixels = (pixels, width, height)
        let length = max(oriented.extent.width, oriented.extent.height)
        let cross = min(oriented.extent.width, oriented.extent.height)
        let sourceWidth = Int(oriented.extent.width), sourceHeight = Int(oriented.extent.height)
        let key = AnalysisKey(sourceSize: oriented.extent.size,
            physicalSize: FilmScanAnalysis.physicalSize(properties: properties, width: sourceWidth, height: sourceHeight),
            previewSize: CGSize(width: width, height: height), pixels: SHA256.hash(data: pixels))
        let layout: FilmLayout
        if let analysis, analysis.key == key {
            layout = FilmScanAnalysis.measuredLayout(analysis.layout, frames: analysis.result.splitFrames, length: length, cross: cross)
        } else {
            let initial = FilmScanAnalysis.layout(width: sourceWidth, height: sourceHeight,
                properties: properties, pixels: pixels, previewWidth: width, previewHeight: height, frames: [])
            let pitches = FilmScanAnalysis.preferredPitches(layout: initial, override: nil, length: length, cross: cross)
            let scaleToPreview = Double(max(width, height)) / length
            let result = FilmFrameDetection.analyze(pixels: pixels, width: width, height: height, performance: &performance,
                preferredPitches: pitches.map { $0 * scaleToPreview },
                perforationPitch: initial.perforationPitch.map { $0 * length * scaleToPreview }, format: initial.format)
            analysis = (key, initial, result)
            layout = FilmScanAnalysis.measuredLayout(initial, frames: result.splitFrames, length: length, cross: cross)
        }
        // A custom ICC can have no CGColorSpace name; retain its selected label then.
        return SourceInfo(width: sourceWidth, height: sourceHeight, depth: cg.bitsPerComponent, hasProfile: profiled, isFFF: isFFF, profileName: space.name as String? ?? inputSpace, layout: layout)
    }

    static func colorSpace(_ name: String) -> CGColorSpace {
        CGColorSpace(name: name == "Adobe RGB" ? CGColorSpace.adobeRGB1998 : name == "Linear sRGB" ? CGColorSpace.linearSRGB : name == "Display P3" ? CGColorSpace.displayP3 : CGColorSpace.sRGB)!
    }

    func close(keepingAnalysis: Bool = false) {
        source = nil; preview = nil; basePreview = nil; displayCache = nil
        if !keepingAnalysis { analysis = nil }
        detectionPixels = nil; sourcePixels = nil; refinedDetection = nil; preparedSource = false
        stripEvidence = nil
        sourceIdentifier = UUID()
        renderContext?.clearCaches()
        if hasAccess { accessURL?.stopAccessingSecurityScopedResource() }
        accessURL = nil; hasAccess = false
    }

    /// Normalized rectangles use top-left coordinates, unlike Core Image's bottom-left origin.
    nonisolated static func pixelRect(_ crop: FilmRect, extent: CGRect) -> CGRect {
        CGRect(x: extent.minX + crop.x * extent.width, y: extent.minY + (1 - crop.y - crop.height) * extent.height,
               width: crop.width * extent.width, height: crop.height * extent.height).integral.intersection(extent)
    }

    /// Slicing changes geometry only; removed tone/curve fields cannot affect output.
    private func cropped(_ input: CIImage, frame: FilmFrame) -> CIImage {
        var image = input.cropped(to: Self.pixelRect(frame.crop, extent: input.extent))
        image = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
        if frame.rotation != 0 { image = image.transformed(by: CGAffineTransform(rotationAngle: frame.rotation * .pi / 180)) }
        return image
    }

    /// Strip previews and exports place rotated crops in their original slots.
    /// Rotated frame edges are clipped by that slot; individual exports keep the full rotated frame.
    private func rendered(_ input: CIImage, project: FilmProject, frame: FilmFrame?) -> CIImage {
        if let frame { return cropped(input, frame: frame) }
        var strip = input
        for item in project.frames {
            // Unchanged frames already match the strip; compositing them again can
            // resample fractional preview edges and alter otherwise untouched pixels.
            if item.rotation == 0 { continue }
            let slot = Self.pixelRect(item.crop, extent: input.extent)
            let rotated = cropped(input, frame: item)
            let placed = rotated.transformed(by: CGAffineTransform(translationX: slot.midX - rotated.extent.midX, y: slot.midY - rotated.extent.midY)).cropped(to: slot)
            strip = placed.composited(over: strip)
        }
        return strip.cropped(to: input.extent)
    }

    /// Bound RGBAh display output to 128 MiB and 8192 pixels per side, never enlarging the source.
    /// Rounded tiers avoid rendering for every small trackpad change; exports remain unrestricted.
    nonisolated static func displayLimit(_ requested: CGFloat, size: CGSize) -> CGFloat {
        guard requested.isFinite, requested > 0, size.width > 0, size.height > 0 else { return 0 }
        let longest = max(size.width, size.height)
        let tier = requested <= 1800 ? requested : (requested / 512).rounded(.up) * 512
        let budget = sqrt(16_777_216 / (size.width * size.height)) * longest
        return min(tier, longest, 8192, budget)
    }

    func render(project: FilmProject, frame: FilmFrame?, displayLongSide: CGFloat? = nil) throws -> CGImage {
        guard let preview, let basePreview else { throw FilmFailure(message: filmText("请先导入扫描。", "Import a scan first.", language: AppLanguage.initial())) }
        try Task.checkCancellation()
        if let requested = displayLongSide, let source {
            let size = FilmZoom.sourceSize(width: Int(source.extent.width), height: Int(source.extent.height), frame: frame)
            let limit = Self.displayLimit(requested, size: size)
            if let cache = displayCache, cache.project == project, cache.frame == frame, cache.limit >= limit {
                return cache.image
            }
            let lowResolution = rendered(preview, project: project, frame: frame)
            if limit > max(lowResolution.extent.width, lowResolution.extent.height) + 1 {
                // Crop/rotate from the full source BEFORE downsampling: a short frame must
                // not inherit the entire strip's 1800px limit or upscale already blurred pixels.
                let image = rendered(source, project: project, frame: frame)
                let scale = min(1, limit / max(image.extent.width, image.extent.height))
                let normalized = image.transformed(by: CGAffineTransform(translationX: -image.extent.minX, y: -image.extent.minY))
                // Integral output dimensions enforce the pixel budget while retaining the full bounds.
                let width = max(1, floor(image.extent.width * scale + 0.000001))
                let height = max(1, floor(image.extent.height * scale + 0.000001))
                let scaled = normalized.transformed(by: CGAffineTransform(
                    scaleX: width / normalized.extent.width, y: height / normalized.extent.height))
                guard let result = context.createCGImage(scaled, from: CGRect(x: 0, y: 0, width: width, height: height), format: .RGBAh,
                    colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!) else {
                    throw FilmFailure(message: filmText("预览渲染失败。", "Preview rendering failed.", language: AppLanguage.initial()))
                }
                try Task.checkCancellation()
                displayCache = (project, frame, limit, result)
                return result
            }
        }
        // The untouched strip is already rendered; reuse it for the canvas and thumbnails.
        if frame == nil && !project.frames.contains(where: { $0.rotation != 0 }) { return basePreview }
        let image = rendered(preview, project: project, frame: frame)
        guard let result = context.createCGImage(image, from: image.extent, format: .RGBAh, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!) else {
            throw FilmFailure(message: filmText("预览渲染失败。", "Preview rendering failed.", language: AppLanguage.initial()))
        }
        return result
    }

    /// Render rotated frame thumbnails from the cached preview at their display size.
    func thumbnail(frame: FilmFrame) throws -> CGImage {
        guard let preview else { throw FilmFailure(message: filmText("请先导入扫描。", "Import a scan first.", language: AppLanguage.initial())) }
        let image = cropped(preview, frame: frame)
        let scale = min(1, 96 / image.extent.width, 60 / image.extent.height)
        let scaled = image.transformed(by: CGAffineTransform(scaleX: scale, y: scale))
        // Keep the same extended-linear display path as the main preview.
        guard let result = context.createCGImage(scaled, from: scaled.extent, format: .RGBAh, colorSpace: CGColorSpace(name: CGColorSpace.extendedLinearSRGB)!) else {
            throw FilmFailure(message: filmText("预览渲染失败。", "Preview rendering failed.", language: AppLanguage.initial()))
        }
        return result
    }

    /// Compatibility API keeps transport intervals distinct from effective image crops.
    func detectFrames() throws -> [FilmRect] {
        try detectFrameCandidates().splitFrames
    }

    func detectFrameCandidates() throws -> FilmDetectionResult {
        try Task.checkCancellation()
        guard source != nil, let analysis else { return FilmDetectionResult() }
        return analysis.result
    }

    func sampleFilmBase(at point: CGPoint) throws -> FilmBaseSample {
        guard let source, let region = NegativePixels.sampleRect(point: point, extent: source.extent) else {
            throw NegativeFailure(key: "negative.error.sampleBounds")
        }
        let rect = FilmRect(x: region.minX / source.extent.width,
            y: 1 - region.maxY / source.extent.height,
            width: region.width / source.extent.width, height: region.height / source.extent.height)
        let pixels = try readRegion(rect, maxWidth: 128, maxHeight: 128)
        let horizontal = source.extent.width >= source.extent.height
        guard let sample = FilmBaseSample.estimate(pixels.colors, position: horizontal ? point.x : point.y,
                                                   crossPosition: horizontal ? point.y : point.x, isManual: true) else {
            throw NegativeFailure(key: "negative.error.sampleClipped")
        }
        return sample
    }

    /// All options and intermediate samples are session-local. Accepted crop geometry and matching provenance
    /// enter the document; cancellation never commits a partially refined detection cache.
    func refineFrames(options: FilmDetectionOptions,
                      progress: @Sendable (FilmDetectionProgress) async -> Void) async throws -> FilmDetectionResult {
        try Task.checkCancellation()
        if let cache = refinedDetection, cache.options == options { return cache.result }
        guard let extent = source?.extent, let previewData = detectionPixels, let analysis else { return FilmDetectionResult() }
        let scanLayout = analysis.layout
        let identifier = sourceIdentifier
        let started = ContinuousClock.now
        defer { performance.record(.refinement, since: started) }
        try prepareSourcePixels()
        let horizontal = extent.width >= extent.height
        let length = Double(horizontal ? extent.width : extent.height)
        let cross = Double(horizontal ? extent.height : extent.width)
        let pitches = FilmScanAnalysis.preferredPitches(layout: scanLayout, override: options.format,
                                                        length: length, cross: cross)
        let format = options.format ?? scanLayout.format
        let perforationPitch = format == .film135
            ? scanLayout.perforationPitch.map { $0 * length } : nil
        let previewScale = Double(max(previewData.width, previewData.height)) / length
        let previewPitches = pitches.map { $0 * previewScale }
        var result: FilmDetectionResult
        var samples: [FilmBaseSample]
        if let cached = stripEvidence, cached.format == options.format {
            result = cached.result
            samples = cached.samples
        } else {
            let overview: FilmDetectionResult
            if format != scanLayout.format {
                overview = FilmFrameDetection.analyze(pixels: previewData.pixels, width: previewData.width,
                    height: previewData.height, performance: &performance, preferredPitches: previewPitches,
                    perforationPitch: perforationPitch.map { $0 * previewScale }, format: format)
            } else { overview = analysis.result }
            result = try await analyzeStrip(overview, extent: extent, pitches: pitches,
                perforationPitch: perforationPitch, format: format, preview: previewData, progress: progress)
            try Task.checkCancellation()
            guard identifier == sourceIdentifier else { throw CancellationError() }
            samples = try baseSamples(result, extent: extent)
            stripEvidence = (options.format, result, samples)
        }
        if let manual = options.base {
            // Repeating scene stripes can corroborate one another. Compare the click
            // with the nearest measured gap at the same transverse illumination.
            let nearest = result.gaps.filter { $0.corroborated && !$0.inferred }.min {
                abs($0.center - manual.position) < abs($1.center - manual.position)
            }
            let corrected = manual.encoded - (result.rails?.gradient ?? .zero) * (manual.crossPosition - 0.5)
            let compatible = nearest.map { simd_distance($0.color, corrected) / sqrt(3) <= max(14, 2 * result.tolerance) }
            if compatible != true {
                let overview = FilmFrameDetection.analyze(pixels: previewData.pixels, width: previewData.width,
                    height: previewData.height, performance: &performance, baseColor: manual.encoded,
                    baseCrossPosition: manual.crossPosition,
                    preferredPitches: previewPitches, perforationPitch: perforationPitch.map { $0 * previewScale },
                    format: format)
                // An empty assisted result also invalidates the old gaps. The
                // editor keeps existing crops and reports insufficient evidence.
                result = try await analyzeStrip(overview, extent: extent, pitches: pitches,
                    perforationPitch: perforationPitch, format: format, manualBase: manual,
                    preview: previewData, progress: progress)
                try Task.checkCancellation()
                guard identifier == sourceIdentifier else { throw CancellationError() }
                samples = try baseSamples(result, extent: extent)
            }
            samples.append(manual)
        }
        let model = FilmBaseModel(samples: samples)
        // Measure the film aperture across the strip independently of each frame.
        // Only paired rails inside the holder can support a second, tighter cut.
        let railAperture: FilmFrameCandidate?
        var railProfiles: [FilmCropEdge: FilmBaseModel] = [:]
        if let background = result.scannerBackground, let margin = result.marginColor,
           let rails = result.rails, simd_distance(background, margin) > 35 {
            let inset = rails.fraction
            let strip = horizontal ? FilmRect(y: inset, height: 1 - 2 * inset)
                                   : FilmRect(x: inset, width: 1 - 2 * inset)
            railAperture = FilmFrameDetection.fit(slot: strip, base: margin, tolerance: result.tolerance,
                pixels: previewData.pixels, width: previewData.width, height: previewData.height,
                minimumRays: 6, gradient: rails.gradient)
            // Neither gap samples nor a manual click can establish a continuous
            // side rail. Interpolate only between measurements of the same side.
            let first: FilmCropEdge = horizontal ? .top : .left
            let last: FilmCropEdge = horizontal ? .bottom : .right
            for (edge, side) in [(first, inset), (last, 1 - inset)] {
                railProfiles[edge] = FilmBaseModel(samples: samples.filter { !$0.isManual && $0.crossPosition == side })
            }
        } else { railAperture = nil }
        await progress(FilmDetectionProgress(phase: .base, completed: samples.count, total: samples.count))
        let scaleX = extent.width / Double(previewData.width)
        let scaleY = extent.height / Double(previewData.height)
        for index in result.candidates.indices {
            try Task.checkCancellation()
            guard identifier == sourceIdentifier else { throw CancellationError() }
            var candidate = result.candidates[index]
            let position = horizontal ? candidate.slot.x + candidate.slot.width / 2 : candidate.slot.y + candidate.slot.height / 2
            let adjacent = candidate.adjacentGaps(in: result.gaps, horizontal: horizontal)
            var scores: [FilmCropEdge: Double] = [:], slopes: [FilmCropEdge: Double] = [:]
            let span = horizontal ? candidate.slot.width : candidate.slot.height
            let nearby = samples.filter { abs($0.position - position) <= span * 0.75 }
            let baseSupport = nearby.isEmpty ? (samples.isEmpty ? 0.25 : 0.45) : min(1, 0.55 + Double(nearby.count) * 0.1)
            for edge in FilmCropEdge.allCases {
                try Task.checkCancellation()
                let vertical = edge == .left || edge == .right
                let lower = edge == .left || edge == .top
                let dimension = vertical ? extent.width : extent.height
                let scale = vertical ? scaleX : scaleY
                let evidence = candidate.edges[edge] ?? .insufficient
                let scannerEdge = candidate.scannerEdges.contains(edge)
                let sharedScannerEdge = scannerEdge && vertical != horizontal
                let gap = adjacent[edge]
                scores[edge] = evidence == .reliable ? 0.85 : 0
                guard evidence != .inferred else { continue }
                if gap?.corroborated == false { candidate.edges[edge] = .needsRefinement }
                guard evidence != .reliable || scale > 1.01 || scannerEdge ||
                        options.base != nil || options.calibration != nil else { continue }
                let slotOrigin = vertical ? candidate.slot.x : candidate.slot.y
                let slotSize = vertical ? candidate.slot.width : candidate.slot.height
                let boundary = candidate.crop.position(of: edge)
                let transverse = vertical != horizontal
                let base = model.sample(at: gap?.center ?? position, crossPosition: transverse ? boundary : 0.5,
                                        fallback: candidate.base)
                let acrossSize = vertical ? candidate.slot.height * extent.height : candidate.slot.width * extent.width
                let expected = candidate.expectedEdge(edge, horizontal: horizontal, options: options)
                // Only the straightening component of a rotation conveys tilt.
                // Core Image's positive rotation corrects a clockwise source tilt.
                let angle = options.calibrationAngle.remainder(dividingBy: 90)
                let calibratedSlope = (vertical ? -1.0 : 1.0) * tan(angle * .pi / 180)
                let slopeHint = expected == nil ? gap?.slope : calibratedSlope
                var radius = max(8 * scale, acrossSize * 0.04) / dimension
                if let expected {
                    radius = min(slotSize * 0.24, max(radius, abs(expected - boundary) + 4 * scale / dimension,
                                                    abs(calibratedSlope) * acrossSize / dimension))
                }
                let searchStart: Double, searchEnd: Double
                if let gap {
                    // Start inside this gap, never in the previous exposure. The
                    // source fit requires a real base plateau at the start of a ray.
                    let halfGap = (gap.end - gap.start) / 2
                    let depth = min(slotSize * 0.45, halfGap + radius)
                    searchStart = lower ? gap.center : gap.center - depth
                    searchEnd = lower ? gap.center + depth : gap.center
                } else if evidence == .insufficient {
                    let depth = min(slotSize * 0.45, max(slotSize * 0.24, radius))
                    searchStart = lower ? slotOrigin : slotOrigin + slotSize - depth
                    searchEnd = lower ? slotOrigin + depth : slotOrigin + slotSize
                } else {
                    searchStart = max(slotOrigin, boundary - radius)
                    searchEnd = min(slotOrigin + slotSize, boundary + radius)
                }
                let across = scannerEdge ? candidate.crop : candidate.slot
                let rect = vertical
                    ? FilmRect(x: searchStart, y: across.y, width: searchEnd - searchStart, height: across.height)
                    : FilmRect(x: across.x, y: searchStart, width: across.width, height: searchEnd - searchStart)
                let region = try readRegion(rect, maxWidth: vertical ? 2048 : 129, maxHeight: vertical ? 129 : 2048)
                let edgeBase: FilmBaseSample
                if scannerEdge, let background = result.scannerBackground {
                    edgeBase = FilmBaseSample(position: position, color: FilmBaseSample.linear(background), noise: SIMD3(repeating: 0.0001))
                } else { edgeBase = base }
                var found = FilmEdgeRefinement.boundary(in: region, edge: edge, base: edgeBase,
                    scannerBackground: scannerEdge, expected: scannerEdge ? nil : expected, expectedSlope: slopeHint,
                    maximumBaseOffset: gap == nil ? nil : 2)
                if sharedScannerEdge, evidence != .insufficient, let boundaryResult = found {
                    // Refine within the shared aperture's preview uncertainty. A black subject
                    // occupying an entire local edge must not pull the crop deep into that frame.
                    let inward = lower ? boundaryResult.position - boundary : boundary - boundaryResult.position
                    let allowance: Double
                    if let limit = candidate.scannerLimits[edge] {
                        allowance = max(0, lower ? limit - boundary : boundary - limit) + scale / dimension
                    } else { allowance = (evidence == .needsRefinement ? 5.0 : 3.0) * scale / dimension }
                    if inward > allowance { found = nil }
                }
                let rail = railProfiles[edge]?.railSample(at: position)
                if sharedScannerEdge, let outer = found, !nearby.isEmpty || rail != nil,
                   simd_distance(rail?.color ?? base.color, edgeBase.color) > 0.03 {
                    let depth = slotSize * 0.20
                    let start = lower ? outer.position : max(slotOrigin, outer.position - depth)
                    let end = lower ? min(slotOrigin + slotSize, outer.position + depth) : outer.position
                    let innerRect = vertical
                        ? FilmRect(x: start, y: across.y, width: end - start, height: across.height)
                        : FilmRect(x: across.x, y: start, width: across.width, height: end - start)
                    if end > start {
                        let band = try readRegion(innerRect, maxWidth: vertical ? 2048 : 129,
                                                 maxHeight: vertical ? 129 : 2048)
                        let inner = FilmEdgeRefinement.boundary(in: band, edge: edge, base: rail ?? base,
                            expected: expected, expectedSlope: slopeHint, maximumBaseOffset: 3,
                            requireRailMatch: rail != nil)
                        // The fit must lie beyond the sampled rail and within two
                        // preview pixels of the independently measured aperture.
                        if let inner, inner.evidence == .reliable, let rail, let railAperture,
                           railAperture.edges[edge] == .reliable,
                           (lower ? inner.position > rail.crossPosition : inner.position < rail.crossPosition),
                           abs(inner.position - railAperture.crop.position(of: edge)) <= 2 * scale / dimension {
                            found = inner
                        } else if inner != nil || rail != nil {
                            found?.evidence = .needsRefinement
                            found?.quality = min(outer.quality, 0.4)
                        }
                    }
                }
                // Both sides of a measured gap must stay close to its actual
                // span. A blank sky or underexposed shoulder can run much deeper.
                if let gap, let fit = found {
                    let inset = lower ? fit.position - gap.end : gap.start - fit.position
                    if inset > max(2 * scale / dimension, (gap.end - gap.start) * 0.25) { found = nil }
                }
                if let found {
                    var refined = candidate.crop
                    switch edge {
                    case .left: refined.width += refined.x - found.position; refined.x = found.position
                    case .right: refined.width = found.position - refined.x
                    case .top: refined.height += refined.y - found.position; refined.y = found.position
                    case .bottom: refined.height = found.position - refined.y
                    }
                    if refined.valid {
                        candidate.crop = refined
                        candidate.edges[edge] = gap?.corroborated == false ? .needsRefinement : found.evidence
                        scores[edge] = found.quality
                        slopes[edge] = found.slope
                        continue
                    }
                }
                scores[edge] = evidence == .insufficient ? 0 : 0.4
                if evidence != .insufficient {
                    candidate.edges[edge] = .needsRefinement
                    // The shared scanner aperture already retains its outer envelope. A dark
                    // local subject should preserve that bound, not add a second preview margin.
                    if sharedScannerEdge { continue }
                    // Quantized preview boundaries are uncertain by a source-scaled pixel.
                    let padding = scale / dimension
                    switch edge {
                    case .left: let amount = min(padding, candidate.crop.x); candidate.crop.x -= amount; candidate.crop.width += amount
                    case .right: candidate.crop.width = min(1 - candidate.crop.x, candidate.crop.width + padding)
                    case .top: let amount = min(padding, candidate.crop.y); candidate.crop.y -= amount; candidate.crop.height += amount
                    case .bottom: candidate.crop.height = min(1 - candidate.crop.y, candidate.crop.height + padding)
                    }
                }
            }
            candidate.confidence = candidate.confidenceForEdges(scores, slopes: slopes, adjacent: adjacent,
                baseSupport: baseSupport, horizontal: horizontal, options: options)
            result.candidates[index] = candidate
            await progress(FilmDetectionProgress(phase: .edges, completed: index + 1, total: result.candidates.count))
        }
        try Task.checkCancellation()
        guard identifier == sourceIdentifier else { throw CancellationError() }
        refinedDetection = (options, result)
        return result
    }

    private func analyzeStrip(_ overview: FilmDetectionResult, extent: CGRect, pitches: [Double],
                              perforationPitch: Double?, format: FilmFormat?, manualBase: FilmBaseSample? = nil,
                              preview: (pixels: [UInt8], width: Int, height: Int),
                              progress: @Sendable (FilmDetectionProgress) async -> Void) async throws -> FilmDetectionResult {
        let horizontal = extent.width >= extent.height
        let length = max(extent.width, extent.height), cross = min(extent.width, extent.height)
        guard length > 3600 else { return overview }
        let identifier = sourceIdentifier
        let pixel = 1 / Double(max(preview.width, preview.height))
        var observations = overview.gaps.map { FilmGapObservation(gap: $0, pixel: pixel) }
        // A two-exposure scan without rails has only one measured band.
        // It still constrains the colour of repeated stripes inside a tile.
        let references = overview.gaps.filter { !$0.inferred && ($0.corroborated || $0.quality >= 0.5) }
        let tileLength = min(length, max(1800, cross * 3.5)), step = tileLength * 0.75
        let count = Int(ceil((length - tileLength) / step)) + 1
        for index in 0..<count {
            try Task.checkCancellation()
            guard identifier == sourceIdentifier else { throw CancellationError() }
            // Use integer source coordinates, including the overlap at the final tile.
            let start = min(Double(index) * step, length - tileLength).rounded(.down)
            let span = min(length - start, tileLength.rounded(.up))
            let rect = horizontal ? FilmRect(x: start / length, width: span / length)
                : FilmRect(y: start / length, height: span / length)
            let data = try segmentPixels(rect, horizontal: horizontal)
            let scale = Double(max(data.width, data.height)) / span
            let tile = FilmFrameDetection.analyze(pixels: data.pixels, width: data.width, height: data.height,
                performance: &performance, baseColor: manualBase?.encoded,
                baseCrossPosition: manualBase?.crossPosition ?? 0.5, preferredPitches: pitches.map { $0 * scale },
                perforationPitch: perforationPitch.map { $0 * scale }, format: format)
            // A tile may contain only one stripe of a scene. It must either agree
            // with the strip base or have independent local support.
            for gap in tile.gaps where !gap.inferred {
                var mapped = gap
                mapped.start = (start + gap.start * span) / length
                mapped.end = (start + gap.end * span) / length
                let reference = references.min { abs($0.center - mapped.center) < abs($1.center - mapped.center) }?.color
                if let reference {
                    guard simd_distance(reference, gap.color) / sqrt(3) <= max(20, overview.tolerance * 2) else { continue }
                } else if !gap.corroborated {
                    guard let margin = overview.marginColor,
                          simd_distance(margin, gap.color) / sqrt(3) <= overview.tolerance else { continue }
                }
                let context = min(1, 4 * min(gap.center, 1 - gap.center))
                observations.append(FilmGapObservation(gap: mapped, pixel: 1 / (scale * length), context: context))
            }
            await progress(FilmDetectionProgress(phase: .segments, completed: index + 1, total: count))
        }
        try Task.checkCancellation()
        guard identifier == sourceIdentifier, observations.count > overview.gaps.count else { return overview }
        let gaps = FilmFrameDetection.optimizedGaps(FilmGapObservation.merge(observations),
            pixels: preview.pixels, width: preview.width, height: preview.height,
            preferredPitches: pitches.map { $0 / (pixel * length) },
            perforationPitch: perforationPitch.map { $0 / (pixel * length) }, rails: overview.rails, format: format)
        let assembled = FilmFrameDetection.assemble(gaps: gaps, marginColor: overview.marginColor,
            tolerance: overview.tolerance, pixels: preview.pixels, width: preview.width, height: preview.height,
            rails: overview.rails)
        return assembled.candidates.isEmpty ? overview : assembled
    }

    /// Sample only the interior of measured bands. An inferred band may be
    /// underexposed image content and must never teach the detector its own prediction.
    private func baseSamples(_ result: FilmDetectionResult, extent: CGRect) throws -> [FilmBaseSample] {
        let horizontal = extent.width >= extent.height
        let length = max(extent.width, extent.height), cross = min(extent.width, extent.height)
        var samples: [FilmBaseSample] = []
        func sample(at position: Double, across: Double, span: Double, breadth: Double,
                    slope: Double, reference: SIMD3<Double>) throws -> FilmBaseSample? {
            let center = position + slope * cross / length * (across - 0.5)
            let start = center - span / 2, side = across - breadth / 2
            guard start >= 0, start + span <= 1, side >= 0, side + breadth <= 1 else { return nil }
            let rect = horizontal ? FilmRect(x: start, y: side, width: span, height: breadth)
                : FilmRect(x: side, y: start, width: breadth, height: span)
            let region = try readRegion(rect, maxWidth: 48, maxHeight: 48)
            guard let value = FilmBaseSample.estimate(region.colors, position: position, crossPosition: across),
                  simd_distance(value.encoded, reference) / sqrt(3) <= max(20, 2 * result.tolerance) else { return nil }
            return value
        }

        for gap in result.gaps where gap.corroborated && !gap.inferred && gap.quality >= 0.5 {
            try Task.checkCancellation()
            let span = max(1 / length, (gap.end - gap.start) * 0.4)
            // Tilt can put an axis-aligned patch in the adjacent exposure.
            let drift = abs(gap.slope) * cross
            let breadth = min(0.1, drift > 0 ? span * length / drift : 1)
            for across in [0.23, 0.5, 0.77] {
                let reference = gap.color + (result.rails?.gradient ?? .zero) * (across - 0.5)
                if let value = try sample(at: gap.center, across: across, span: span, breadth: breadth,
                                          slope: gap.slope, reference: reference) {
                    samples.append(value)
                }
            }
        }
        // A continuous film rail can anchor single frames and compensate for
        // shading between gaps. Never sample the black surround as film base.
        if let rails = result.rails, let margin = result.marginColor,
           result.scannerBackground.map({ simd_distance($0, margin) > 35 }) ?? true {
            let count = min(12, result.candidates.count)
            // Include the first and last exposures, even on irregular strips.
            for (across, reference) in [(rails.fraction, rails.first), (1 - rails.fraction, rails.last)] {
                func measure(_ index: Int) throws -> FilmBaseSample? {
                    try Task.checkCancellation()
                    let slot = result.candidates[index].slot
                    let span = horizontal ? slot.width : slot.height
                    let position = (horizontal ? slot.x : slot.y) + span / 2
                    return try sample(at: position, across: across, span: min(0.04, 40 / length, span / 2),
                                      breadth: min(0.02, 32 / cross), slope: 0, reference: reference)
                }
                var previousIndex = 0
                var previous: FilmBaseSample?
                for i in 0..<count {
                    let index = i * (result.candidates.count - 1) / max(1, count - 1)
                    let current = try measure(index)
                    // With a holder, a rejected anchor leaves its neighbors without
                    // a bracket. Read just those local patches at source precision.
                    if result.scannerBackground != nil, index > previousIndex + 1,
                       previous == nil || current == nil {
                        for missing in (previousIndex + 1)..<index {
                            if let local = try measure(missing) { samples.append(local) }
                        }
                    }
                    if let current { samples.append(current) }
                    previousIndex = index
                    previous = current
                }
            }
        }
        return samples
    }

    /// ImageIO may decode a compressed strip again for every cropped CGImage. Share one
    /// raw provider only inside a fixed CPU budget; oversized scans keep the lazy path.
    private func prepareSourcePixels() throws {
        guard !preparedSource, let original = sourcePixels else { return }
        let budget = min(UInt64(256 * 1024 * 1024), ProcessInfo.processInfo.physicalMemory / 8)
        let cg = original.cg
        guard UInt64(cg.bytesPerRow) <= budget / UInt64(cg.height) else { preparedSource = true; return }
        try Task.checkCancellation()
        let started = ContinuousClock.now
        defer { performance.record(.sourceDecode, since: started) }
        guard let bytes = cg.dataProvider?.data, CFDataGetLength(bytes) >= cg.bytesPerRow * cg.height,
              let provider = CGDataProvider(data: bytes),
              let decoded = CGImage(width: cg.width, height: cg.height, bitsPerComponent: cg.bitsPerComponent,
                bitsPerPixel: cg.bitsPerPixel, bytesPerRow: cg.bytesPerRow, space: cg.colorSpace ?? original.space,
                bitmapInfo: cg.bitmapInfo, provider: provider, decode: cg.decode,
                shouldInterpolate: false, intent: cg.renderingIntent) else { preparedSource = true; return }
        try Task.checkCancellation()
        let pixels = NegativeFilePixels(cg: decoded, space: original.space, orientation: sourceOrientation)
        sourcePixels = pixels; source = pixels.image; preparedSource = true
    }

    /// Gap classification needs encoded RGB only. Avoid a float readback plus per-pixel
    /// Swift arrays/pow operations; edge fitting still reads linear source-precision floats.
    private func segmentPixels(_ rect: FilmRect, horizontal: Bool) throws -> (pixels: [UInt8], width: Int, height: Int) {
        let started = ContinuousClock.now
        defer { performance.record(.segmentConversion, since: started) }
        return try autoreleasepool {
            guard let source, let sourcePixels else { throw NegativeFailure(key: "negative.error.decode") }
            let native = Self.pixelRect(rect, extent: source.extent)
            let along = horizontal ? native.width : native.height
            let cross = horizontal ? native.height : native.width
            let scale = min(1, 1800 / along, 512 / cross)
            let width = max(1, Int((native.width * scale).rounded(.down)))
            let height = max(1, Int((native.height * scale).rounded(.down)))
            let image = sourcePixels.region(native)
                .transformed(by: CGAffineTransform(translationX: -native.minX, y: -native.minY))
                .transformed(by: CGAffineTransform(scaleX: Double(width) / native.width, y: Double(height) / native.height))
            var pixels = [UInt8](repeating: 0, count: width * height * 4)
            context.render(image, toBitmap: &pixels, rowBytes: width * 4,
                bounds: CGRect(x: 0, y: 0, width: width, height: height), format: .RGBA8, colorSpace: Self.colorSpace("sRGB"))
            return (pixels, width, height)
        }
    }

    /// Bound float readback to at most 2048 × 129 pixels for edge work. Cropping the
    /// CGImage first avoids uploading the whole scan for each small Core Image request.
    private func readRegion(_ rect: FilmRect, maxWidth: Int, maxHeight: Int) throws -> FilmPixelRegion {
        let started = ContinuousClock.now
        defer { performance.record(.regionRead, since: started) }
        return try autoreleasepool {
            guard let source, let sourcePixels else { throw NegativeFailure(key: "negative.error.decode") }
            let native = Self.pixelRect(rect, extent: source.extent)
            guard native.width >= 1, native.height >= 1 else { throw NegativeFailure(key: "negative.error.sampleBounds") }
            let width = min(maxWidth, Int(native.width)), height = min(maxHeight, Int(native.height))
            let image = sourcePixels.region(native)
                .transformed(by: CGAffineTransform(translationX: -native.minX, y: -native.minY))
                .transformed(by: CGAffineTransform(scaleX: Double(width) / native.width, y: Double(height) / native.height))
            var pixels = [Float](repeating: 0, count: width * height * 4)
            context.render(image, toBitmap: &pixels, rowBytes: width * 16,
                bounds: CGRect(x: 0, y: 0, width: width, height: height), format: .RGBAf, colorSpace: NegativePixels.linear)
            let colors = try stride(from: 0, to: pixels.count, by: 4).map { offset in
                let value = SIMD3<Double>(Double(pixels[offset]), Double(pixels[offset + 1]), Double(pixels[offset + 2]))
                guard (0..<3).allSatisfy({ value[$0].isFinite }) else { throw NegativeFailure(key: "negative.error.decode") }
                return value
            }
            return FilmPixelRegion(rect: FilmRect(x: Double(native.minX / source.extent.width),
                y: 1 - Double(native.maxY / source.extent.height), width: Double(native.width / source.extent.width),
                height: Double(native.height / source.extent.height)), width: width, height: height, colors: colors,
                sourceSize: native.size)
        }
    }

    /// Import classification and explicit gap detection use the same sampled pixels.
    private func previewPixels() -> ([UInt8], Int, Int) {
        guard let preview else { return ([], 0, 0) }
        let start = ContinuousClock.now
        defer { performance.record(.pixels, since: start) }
        let width = Int(preview.extent.width), height = Int(preview.extent.height)
        var pixels = [UInt8](repeating: 0, count: width * height * 4)
        context.render(preview, toBitmap: &pixels, rowBytes: width * 4, bounds: preview.extent, format: .RGBA8, colorSpace: Self.colorSpace("sRGB"))
        return (pixels, width, height)
    }

    func export(project: FilmProject, frame: FilmFrame?, to url: URL, sourceIdentifier expectedSource: UUID? = nil) throws {
        let start = ContinuousClock.now
        defer { performance.record(.export, since: start) }
        try Task.checkCancellation()
        // A queued retry must never apply an old crop snapshot to a replacement scan.
        if let expectedSource, expectedSource != sourceIdentifier {
            throw FilmFailure(message: filmText("原始扫描已改变，请重新设置导出。", "The source scan changed. Configure a new export.", language: AppLanguage.initial()))
        }
        try prepareSourcePixels()
        try autoreleasepool {
            guard let source else { throw FilmFailure(message: filmText("请先导入扫描。", "Import a scan first.", language: AppLanguage.initial())) }
            let image = rendered(source, project: project, frame: frame)
            let space = Self.colorSpace(project.exportJPEG ? "sRGB" : "Adobe RGB")
            if project.exportJPEG {
                // JPEG has no alpha: flatten the rotated crop onto white in linear light
                // before encoding, so transparent corners and antialiased edges stay clean.
                let white = CIImage(color: CIColor(red: 1, green: 1, blue: 1, alpha: 1)).cropped(to: image.extent)
                let opaque = image.composited(over: white)
                try context.writeJPEGRepresentation(of: opaque, to: url, colorSpace: space, options: [kCGImageDestinationLossyCompressionQuality as CIImageRepresentationOption: project.jpegQuality])
            } else {
                try context.writeTIFFRepresentation(of: image, to: url, format: .RGBA16, colorSpace: space, options: [:])
            }
        }
    }
}
#endif
