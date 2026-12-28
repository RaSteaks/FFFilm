import Foundation
import WidgetKit

struct CameraWidgetEntry: TimelineEntry, Sendable {
    let date: Date
    let snapshot: CameraWidgetSnapshot?
}

struct CameraTimelineProvider: TimelineProvider {
    func placeholder(in context: Context) -> CameraWidgetEntry {
        CameraWidgetEntry(date: .now, snapshot: .gallery)
    }

    func getSnapshot(in context: Context, completion: @escaping @Sendable (CameraWidgetEntry) -> Void) {
        completion(CameraWidgetEntry(date: .now, snapshot: context.isPreview ? .gallery : CameraWidgetStore.shared?.read()))
    }

    func getTimeline(in context: Context, completion: @escaping @Sendable (Timeline<CameraWidgetEntry>) -> Void) {
        // Only the app can advance the roll. A missing snapshot must never display the gallery's numbers.
        let entry = CameraWidgetEntry(date: .now, snapshot: CameraWidgetStore.shared?.read())
        completion(Timeline(entries: [entry], policy: .never))
    }
}
