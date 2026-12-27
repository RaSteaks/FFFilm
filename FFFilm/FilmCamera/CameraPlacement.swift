#if os(iOS)
import CoreGraphics

/// Where the picture and the lens stops go in the space the controls leave.
/// The window, aspect and type size determine it, never what is open.
struct CameraPlacement: Equatable {
    static let stopsHeight: CGFloat = 46
    private static let margin: CGFloat = 8

    /// Space above and below the picture.
    let top: CGFloat
    let bottom: CGFloat
    /// Distance of the lens stops from the lower edge of the space.
    let stops: CGFloat
    /// Space for a ruler, its caption, the readings and the gap above the shutter.
    let dialsHeight: CGFloat

    static func controlsHeight(largeText: Bool) -> CGFloat { largeText ? 142 : 134 }

    /// The frame selector shares the header, so spend the space below the
    /// film first, then center it between the header and the controls. Use
    /// the same allowance in Auto so entering Pro doesn't shift the composition.
    init(picture height: CGFloat, in space: CGFloat, shutterBelow: Bool, largeText: Bool = false) {
        // Allow for the larger status line below the ruler. Reserve the same
        // space before the first dial appears, including after rotation.
        dialsHeight = Self.controlsHeight(largeText: largeText)
        let slack = max(0, space - height)
        let band = Self.stopsHeight + 2 * Self.margin
        if shutterBelow {
            top = max(0, slack - dialsHeight) / 2
        } else if slack >= band {
            // Beside the shutter a wide frame leaves room below it. Keep the
            // stops there instead of over the picture.
            top = (slack - band) / 2
        } else {
            top = slack / 2
        }
        bottom = slack - top
        // Entirely below the picture or entirely on it, never across its edge.
        // Above the shutter they rest next to it, so the controls read as one group.
        let below = shutterBelow ? Self.margin : (bottom - Self.stopsHeight) / 2
        stops = below >= Self.margin && below + Self.stopsHeight + Self.margin <= bottom ? below : bottom + Self.margin
    }
}
#endif
