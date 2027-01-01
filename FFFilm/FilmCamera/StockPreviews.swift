#if os(iOS)
import SwiftUI

/// One frozen finder frame, developed with every film. The strip and the
/// catalogue each keep their own until the framing or exposure recipe changes.
@MainActor @Observable
final class StockPreviews {
    private(set) var images: [CameraLook: CGImage] = [:]
    /// Hold the frozen sample only while a retry is possible. Moving subjects
    /// must see the same exposure on the successful and retried cells.
    private var retry: Retry?
    @ObservationIgnored private var lastZoom: CGFloat?

    var incomplete: Bool { retry != nil }

    private struct Retry {
        let comparison: FilmCameraModel.Comparison
        let worker: StockThumbnails
        let missing: [CameraLook]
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
        let selected = model.preferences.look
        let worker: StockThumbnails
        var remaining: [CameraLook]
        if let retry, retry.comparison == comparison {
            worker = retry.worker
            remaining = retry.missing
            self.retry = nil
        } else {
            retry = nil
            images = [:]
            guard let sample = model.comparisonSample() else { return }
            worker = StockThumbnails(source: sample.image, recipe: sample.recipe)
            remaining = [selected] + model.preferences.looks.filter { $0 != selected }
        }
        // One failure must not cost the others their preview. GPU work can also
        // fail for a moment while a photo is being processed, so try it again.
        for round in 0..<3 where !remaining.isEmpty {
            if round > 0 { try? await Task.sleep(for: .milliseconds(500 * round)) }
            var pending = remaining[...]
            while let next = pending.first {
                guard !Task.isCancelled else { return }
                switch next {
                case .stock:
                    let count = round == 0 && next != selected ? StockThumbnails.batchSize : 1
                    var stocks: [FilmStock] = []
                    for look in pending.prefix(count) {
                        guard case .stock(let stock) = look else { break }
                        stocks.append(stock)
                    }
                    pending = pending.dropFirst(stocks.count)
                    guard let developed = try? await worker.thumbnails(stocks[...]) else { continue }
                    guard !Task.isCancelled, model.comparison == comparison else { return }
                    for (stock, image) in developed { images[.stock(stock)] = image }
                case .lut(let id, _):
                    pending = pending.dropFirst()
                    // Load one cube at a time on the thumbnail actor. Failures
                    // stay in remaining and use the same retry path as stocks.
                    let library = model.preferences.luts
                    guard let item = library.items.first(where: { $0.id == id }),
                          let image = try? await worker.thumbnail(for: item, file: library.source(for: item)) else { continue }
                    guard !Task.isCancelled, model.comparison == comparison else { return }
                    images[next] = image
                }
            }
            remaining.removeAll { images[$0] != nil }
        }
        guard !remaining.isEmpty, !Task.isCancelled, model.comparison == comparison else { return }
        retry = Retry(comparison: comparison, worker: worker, missing: remaining)
    }
}
#endif
