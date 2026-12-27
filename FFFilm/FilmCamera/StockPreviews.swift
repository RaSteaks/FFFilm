#if os(iOS)
import SwiftUI

/// One frozen finder frame, developed with every film. The strip and the
/// catalogue each keep their own until the framing or exposure recipe changes.
@MainActor @Observable
final class StockPreviews {
    private(set) var images: [FilmStock: CGImage] = [:]
    /// Hold the frozen sample only while a retry is possible. Moving subjects
    /// must see the same exposure on the successful and retried cells.
    private var retry: Retry?
    @ObservationIgnored private var lastZoom: CGFloat?

    var incomplete: Bool { retry != nil }

    private struct Retry {
        let comparison: FilmCameraModel.Comparison
        let worker: StockThumbnails
        let missing: [FilmStock]
    }

    func render(_ comparison: FilmCameraModel.Comparison, of model: FilmCameraModel) async {
        guard !Task.isCancelled, model.comparison == comparison else { return }
        let previousZoom = lastZoom
        lastZoom = comparison.zoom
        if let previousZoom, previousZoom != comparison.zoom {
            // The view cancels this task on the next pinch update. Wait for
            // the crop to settle before developing all stocks from one frame.
            do { try await Task.sleep(for: .milliseconds(180)) } catch { return }
            guard !Task.isCancelled, model.comparison == comparison else { return }
        }
        let selected = model.preferences.stock
        let worker: StockThumbnails
        var remaining: [FilmStock]
        if let retry, retry.comparison == comparison {
            worker = retry.worker
            remaining = retry.missing
            self.retry = nil
        } else {
            retry = nil
            images = [:]
            guard let sample = model.comparisonSample() else { return }
            worker = StockThumbnails(source: sample.image, recipe: sample.recipe)
            remaining = [selected] + FilmStock.allCases.filter { $0 != selected }
        }
        // One failure must not cost the others their preview. GPU work can also
        // fail for a moment while a photo is being processed, so try it again.
        for round in 0..<3 where !remaining.isEmpty {
            if round > 0 { try? await Task.sleep(for: .milliseconds(500 * round)) }
            var pending = remaining[...]
            while let next = pending.first {
                guard !Task.isCancelled else { return }
                let count = round == 0 && next != selected ? StockThumbnails.batchSize : 1
                let batch = pending.prefix(count)
                pending = pending.dropFirst(batch.count)
                // Keep failures in remaining. Retry them individually so one
                // bad response cannot hide the neighbouring stocks.
                guard let developed = try? await worker.thumbnails(batch) else { continue }
                guard !Task.isCancelled, model.comparison == comparison else { return }
                images.merge(developed) { _, new in new }
            }
            remaining.removeAll { images[$0] != nil }
        }
        guard !remaining.isEmpty, !Task.isCancelled, model.comparison == comparison else { return }
        retry = Retry(comparison: comparison, worker: worker, missing: remaining)
    }
}
#endif
