#if os(iOS)
import SwiftUI

/// Whether the finder shows the film edges, and on which sides. One question for
/// the photographer, although a framed photo needs the position even when they are off.
enum FilmEdgeChoice: String, CaseIterable {
    case off, automatic, topBottom, leftRight

    var nameKey: String {
        switch self {
        case .off: "camera.edges.off"
        case .automatic: "camera.auto"
        case .topBottom: "camera.edges.topBottom"
        case .leftRight: "camera.edges.leftRight"
        }
    }
}

extension CameraPreferences {
    var edges: FilmEdgeChoice {
        get {
            guard framePreview else { return .off }
            return switch edgePosition {
            case .automatic: .automatic
            case .topBottom: .topBottom
            case .leftRight: .leftRight
            }
        }
        set {
            framePreview = newValue != .off
            switch newValue {
            // Framed photos keep the last position.
            case .off: break
            case .automatic: edgePosition = .automatic
            case .topBottom: edgePosition = .topBottom
            case .leftRight: edgePosition = .leftRight
            }
        }
    }
}

/// A picture with its perforated sides, in the surrounding text colour.
struct FilmEdgeGlyph: View {
    let choice: FilmEdgeChoice

    var body: some View {
        Canvas { context, size in
            let bounds = CGRect(origin: .zero, size: size)
            let sides = choice == .leftRight
            let picture = choice == .off ? bounds.insetBy(dx: 3, dy: 3)
                : bounds.insetBy(dx: sides ? 7 : 1, dy: sides ? 1 : 7)
            context.stroke(Path(roundedRect: picture.insetBy(dx: 0.75, dy: 0.75), cornerRadius: 2.5),
                           with: .foreground, lineWidth: 1.5)
            if choice == .automatic {
                context.draw(Text(verbatim: "A").font(.system(size: 9, weight: .bold)),
                             at: CGPoint(x: bounds.midX, y: bounds.midY))
            }
            guard choice != .off else { return }
            for index in 0..<4 {
                let along = (CGFloat(index) + 0.5) / 4
                for far in [false, true] {
                    let center = sides
                        ? CGPoint(x: far ? size.width - 2.5 : 2.5, y: 1 + along * (size.height - 2))
                        : CGPoint(x: 1 + along * (size.width - 2), y: far ? size.height - 2.5 : 2.5)
                    let hole = CGRect(x: center.x - 1.5, y: center.y - 1.5, width: 3, height: 3)
                    context.fill(Path(roundedRect: hole, cornerRadius: 0.8), with: .foreground)
                }
            }
        }
        .frame(width: 28, height: 28)
        .accessibilityHidden(true)
    }
}
#endif
