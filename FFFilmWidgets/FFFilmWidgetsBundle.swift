import SwiftUI
import WidgetKit

@main
struct FFFilmWidgetsBundle: WidgetBundle {
    var body: some Widget {
        FilmCameraWidget()
        FilmCameraControl()
    }
}
