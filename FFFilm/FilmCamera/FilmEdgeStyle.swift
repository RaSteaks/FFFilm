#if os(iOS)
import CoreGraphics

/// The latent bar code on the edge of a 135 negative: a clock track beside the
/// perforations and a data track along the film edge. Numbers were read off
/// photographs of these films, or taken from the manufacturer's data sheet
/// (see docs/film-camera.md). Slide and CineStill edges carry no bar code.
nonisolated struct FilmEdgeCode {
    let product: Int
    let generation: Int

    init?(_ stock: FilmStock) {
        switch stock {
        case .gold200: (product, generation) = (96, 12)
        // FUJIFILM 400 (made in the USA) prints UltraMax 400's own number.
        case .ultramax400, .fuji400: (product, generation) = (95, 7)
        case .c200: (product, generation) = (39, 1)
        case .xtra400: (product, generation) = (39, 4)
        case .portra400: (product, generation) = (95, 13)
        case .ektar100: (product, generation) = (95, 11)
        case .triX400, .e100, .provia100f, .cine50d, .cine400d, .cine800t: return nil
        }
    }

    /// MSB first. The two unassigned positions stay clear. The half-frame
    /// designation is a print mark, not a second exposure in the roll ledger.
    func tracks(frame: Int, half: Bool) -> (clock: Int, data: Int) {
        let stock = (product << 13) | (generation << 8)
        let payload = stock | (frame << 2) | (half ? 2 : 0)
        let parity = payload.nonzeroBitCount & 1
        let data = (0b101010 << 25) | (payload << 5) | (parity << 4) | 0b0101
        return (0b11111_01010101_01010101_01010101_11, data)
    }
}

/// How one film prints its edges. Positions along the film are in perforations
/// from the centre of the frame number; heights are in millimetres from the
/// physical film edge. Batch and emulsion numbers are left out: they belong to
/// one coating, and inventing one would claim a film that never existed.
nonisolated struct FilmEdgeStyle {
    typealias Band = ClosedRange<CGFloat>

    enum Face {
        /// Kodak's bold sans. Frame numbers are set wider than the wording.
        case kodak
        /// The lighter, narrower sans on US-made FUJIFILM 400.
        case kodakLight
        /// Dot-matrix characters of the LED printers at Fujifilm and Harman.
        case matrix(footed: Bool)
    }

    enum HalfMark {
        case arrowBelow, arrow, pentagon, wedge
    }

    /// Lines through the perforation row. `offset` is measured from the middle
    /// of the holes towards the film edge.
    struct Stripe {
        let color: CGColor
        let offset: CGFloat
        let width: CGFloat
        /// Printed on this part of every eight perforations, or without a break.
        var span: ClosedRange<CGFloat>?
        var bothEdges = false
    }

    struct Word {
        let text: String
        let start: CGFloat
        let band: Band
    }

    /// How far exposure spreads around the print, in millimetres, and its colour.
    /// The faint skirt of a mark exposes fewer layers and turns deep orange.
    struct Fringe {
        let color: CGColor
        let sigma: CGFloat
        let strength: CGFloat
    }

    /// The unexposed film after processing. A negative keeps coloured couplers
    /// in its green and red layers. Scanners subtract that orange mask, which
    /// leaves a warm black. A slide keeps its full dye density, nearly neutral.
    let base: CGColor
    let ink: CGColor
    let fringe: Fringe
    /// The slit edge of the acetate, a fine line where it catches the light.
    let cut: CGColor
    /// An inverted scan of a negative shows the light through the holes as black.
    let hole: CGColor
    /// The punched wall of a perforation. Dark film refracts light into it.
    let rim: CGColor
    var isSlide = false
    let face: Face
    let half: HalfMark
    /// Where the number falls between two holes, and on a frame too short for
    /// the whole eight-perforation pattern, where it leaves room for the name.
    let phase: CGFloat
    let shortPhase: CGFloat
    let topNumber: Band?
    let bottomNumber: Band
    let topHalf: (center: CGFloat, band: Band)?
    let bottomHalf: (center: CGFloat, band: Band)
    /// Start of the bars, distance to the half-frame bars, bar width, and the
    /// heights where the data track ends and the clock track ends.
    let code: (start: CGFloat, half: CGFloat, module: CGFloat, split: CGFloat, height: CGFloat)?
    let stripes: [Stripe]

    private static func p3(_ red: CGFloat, _ green: CGFloat, _ blue: CGFloat) -> CGColor {
        CGColor(colorSpace: CGColorSpace(name: CGColorSpace.displayP3)!,
                components: [red / 255, green / 255, blue / 255, 1])!
    }

    private static let blackHole = p3(2, 1, 1)
    private static let openHole = p3(243, 246, 241)
    private static let kodakFringe = Fringe(color: p3(178, 84, 20), sigma: 0.045, strength: 0.75)
    // LED spots are small and steep, so they leave a narrow skirt.
    private static let fujiFringe = Fringe(color: p3(196, 118, 18), sigma: 0.030, strength: 0.50)
    // Without an anti-halation layer the print glows like any other light.
    private static let cineFringe = Fringe(color: p3(206, 60, 18), sigma: 0.095, strength: 0.52)
    private static let kodakGold = p3(222, 192, 128)
    private static let fujiYellow = p3(234, 201, 68)

    static func style(for stock: FilmStock) -> FilmEdgeStyle {
        switch stock {
        case .gold200, .ultramax400, .portra400, .ektar100:
            FilmEdgeStyle(base: p3(25, 13, 8), ink: kodakGold, fringe: kodakFringe,
                          cut: p3(84, 34, 18), hole: blackHole, rim: p3(98, 24, 12),
                          face: .kodak, half: .arrowBelow, phase: 0.8, shortPhase: 0.16,
                          topNumber: 0.42...1.58, bottomNumber: 0.40...1.74,
                          topHalf: nil, bottomHalf: (3.9, 0.98...1.85),
                          code: (0.38, 3.98, 0.405, 1.08, 2.16), stripes: [])
        case .fuji400:
            FilmEdgeStyle(base: p3(25, 13, 8), ink: kodakGold, fringe: kodakFringe,
                          cut: p3(84, 34, 18), hole: blackHole, rim: p3(98, 24, 12),
                          face: .kodakLight, half: .arrowBelow, phase: 0.95, shortPhase: 0.3,
                          topNumber: 0.42...1.58, bottomNumber: 0.40...1.74,
                          topHalf: nil, bottomHalf: (3.86, 0.98...1.85),
                          code: (0.33, 3.98, 0.405, 1.08, 2.16), stripes: [])
        case .triX400:
            FilmEdgeStyle(base: p3(19, 19, 19), ink: p3(213, 213, 213),
                          fringe: Fringe(color: p3(128, 128, 128), sigma: 0.035, strength: 0.55),
                          cut: p3(92, 92, 92), hole: blackHole, rim: p3(72, 72, 72),
                          face: .kodak, half: .arrowBelow, phase: 0.8, shortPhase: 0.16,
                          topNumber: 0.42...1.58, bottomNumber: 0.40...1.74,
                          topHalf: nil, bottomHalf: (3.9, 0.98...1.85), code: nil, stripes: [])
        case .e100:
            FilmEdgeStyle(base: p3(16, 14, 12), ink: p3(216, 176, 106),
                          fringe: Fringe(color: p3(150, 82, 24), sigma: 0.035, strength: 0.60),
                          cut: p3(112, 112, 108), hole: openHole, rim: p3(150, 154, 152), isSlide: true,
                          face: .kodak, half: .arrowBelow, phase: 0.3, shortPhase: 0.3,
                          topNumber: 0.42...1.58, bottomNumber: 0.40...1.74,
                          topHalf: nil, bottomHalf: (3.95, 0.98...1.85), code: nil, stripes: [])
        case .c200:
            FilmEdgeStyle(base: p3(33, 23, 14), ink: fujiYellow, fringe: fujiFringe,
                          cut: p3(92, 60, 36), hole: blackHole, rim: p3(112, 54, 24),
                          face: .matrix(footed: false), half: .arrow, phase: 0.67, shortPhase: 0.5,
                          topNumber: 0.30...1.78, bottomNumber: 0.18...1.68,
                          topHalf: (4.09, 0.52...1.72), bottomHalf: (4.16, 0.26...1.40),
                          code: (0.44, 4.13, 0.455, 0.88, 2.12),
                          // The data sheet's one unbroken and two broken lines, seen as a positive.
                          stripes: [Stripe(color: p3(232, 50, 39), offset: 0, width: 0.31),
                                    Stripe(color: p3(96, 143, 41), offset: 0.70, width: 0.25, span: 4.24...8.32),
                                    Stripe(color: p3(96, 143, 41), offset: -0.70, width: 0.25, span: 4.24...8.32)])
        case .xtra400:
            FilmEdgeStyle(base: p3(34, 22, 15), ink: fujiYellow, fringe: fujiFringe,
                          cut: p3(94, 58, 36), hole: blackHole, rim: p3(112, 52, 24),
                          face: .matrix(footed: false), half: .arrow, phase: 0.72, shortPhase: 0.5,
                          topNumber: 0.30...1.78, bottomNumber: 0.18...1.68,
                          topHalf: (4.08, 0.52...1.72), bottomHalf: (4.18, 0.26...1.40),
                          code: (0.44, 4.13, 0.455, 0.88, 2.12),
                          stripes: [Stripe(color: p3(88, 146, 62), offset: 0.53, width: 0.17, bothEdges: true),
                                    Stripe(color: p3(204, 58, 48), offset: -0.27, width: 0.68, span: 3.97...8.06,
                                           bothEdges: true)])
        case .provia100f:
            FilmEdgeStyle(base: p3(13, 11, 10), ink: p3(206, 162, 62),
                          fringe: Fringe(color: p3(126, 80, 16), sigma: 0.026, strength: 0.45),
                          cut: p3(112, 114, 112), hole: openHole, rim: p3(146, 152, 152), isSlide: true,
                          face: .matrix(footed: false), half: .pentagon, phase: 0.82, shortPhase: 0,
                          topNumber: 0.28...1.95, bottomNumber: 0.15...1.66,
                          topHalf: nil, bottomHalf: (3.99, 0.28...1.50), code: nil, stripes: [])
        case .cine50d, .cine400d, .cine800t:
            FilmEdgeStyle(base: p3(27, 14, 12), ink: p3(249, 239, 108), fringe: cineFringe,
                          cut: p3(108, 50, 28), hole: blackHole, rim: p3(168, 70, 30),
                          face: .matrix(footed: true), half: .wedge, phase: 0.74, shortPhase: 1.74,
                          topNumber: nil, bottomNumber: 0.06...1.70,
                          topHalf: nil, bottomHalf: (4.24, 0.52...1.52), code: nil, stripes: [])
        }
    }

    /// Fujifilm ends a roll with "E" where frame 37 would be, and prints nothing after it.
    static func number(for stock: FilmStock, slot: Int) -> String? {
        guard slot >= 0 else { return nil }
        guard stock == .c200 || stock == .xtra400 || stock == .provia100f, slot > RollPosition.length else {
            return String(slot)
        }
        return slot == RollPosition.length + 1 ? "E" : nil
    }

    /// The wording beside a frame number. Several films vary it along the roll.
    static func words(for stock: FilmStock, slot: Int) -> [Word] {
        let text: Band = 0.42...1.58
        let fuji: Band = 0.85...1.78
        switch stock {
        case .gold200, .ultramax400:
            let code = stock == .gold200 ? "GB 200-7" : "GC 400"
            if slot == 3 { return [Word(text: "KODAK FILM", start: 1.5, band: text)] }
            // Even frames start with the brand, odd frames with the film.
            return [Word(text: slot.isMultiple(of: 2) ? "KODAK|" + code : code + "|KODAK", start: 1.5, band: text)]
        case .fuji400: return [Word(text: "FUJI 400", start: 1.45, band: text)]
        case .triX400: return [Word(text: "KODAK|400TX", start: 1.5, band: text)]
        case .portra400, .ektar100:
            return [Word(text: "KODAK|" + stock.name, start: 1.5, band: text)]
        case .e100: return [Word(text: "KODAK|E100", start: 1.62, band: text)]
        case .c200, .xtra400:
            var words = [Word(text: stock == .c200 ? "200" : "S-400", start: stock == .c200 ? 1.73 : 1.53, band: fuji)]
            // Four entries take turns after the half frame: the maker, a batch
            // number (left out), the roll length and the film generation.
            switch ((slot % 4) + 4) % 4 {
            case 1: words.append(Word(text: "FUJI", start: 5.62, band: fuji))
            case 3: words.append(Word(text: "36", start: 5.85, band: 1.24...1.78))
            case 0: words.append(Word(text: stock == .c200 ? "CA24" : "CH25", start: 5.62, band: fuji))
            default: break
            }
            return words
        case .provia100f: return [Word(text: "FUJI RDP\u{2162}", start: 2.92, band: 0.93...1.90)]
        case .cine50d: return [Word(text: "CINESTILL 50D", start: 0.75, band: 0.34...1.72)]
        case .cine400d: return [Word(text: "CINESTILL 400D", start: -1.6, band: 0.34...1.72)]
        case .cine800t: return [Word(text: "CINESTILL 800T", start: -1.6, band: 0.34...1.72)]
        }
    }
}

/// Characters as the edge printers expose them: a square LED spot stepping
/// along each stroke. One set of strokes covers the thin wording and the heavy
/// frame numbers, and slopes come out as the steps seen on the film.
nonisolated enum EdgeMatrix {
    /// Spot spacing in millimetres. Larger characters have more dots, not larger ones.
    static let dot: CGFloat = 0.072
    /// Lit part of the spacing. The rest is the hairline between two spots.
    static let fill: CGFloat = 0.92

    /// Stroke centre lines in a unit box with the origin at the lower left.
    private static func strokes(_ character: Character, footed: Bool) -> [[(CGFloat, CGFloat)]] {
        switch character {
        case "0": [[(0.24, 0), (0.76, 0), (1, 0.16), (1, 0.84), (0.76, 1), (0.24, 1), (0, 0.84), (0, 0.16), (0.24, 0)]]
        case "1": footed ? [[(0.12, 0.76), (0.5, 1), (0.5, 0)], [(0.04, 0), (0.96, 0)]]
                         : [[(0.22, 0.8), (0.58, 1), (0.58, 0)]]
        case "2": [[(0, 0.8), (0, 0.86), (0.24, 1), (0.76, 1), (1, 0.84), (1, 0.62), (0, 0.12), (0, 0), (1, 0)]]
        case "3": [[(0, 0.84), (0.24, 1), (0.76, 1), (1, 0.84), (1, 0.64), (0.78, 0.52), (0.4, 0.52)],
                   [(0.78, 0.52), (1, 0.38), (1, 0.16), (0.76, 0), (0.24, 0), (0, 0.16)]]
        case "4": [[(0.74, 0), (0.74, 1), (0, 0.3), (1, 0.3)]]
        case "5": [[(1, 1), (0.06, 1), (0, 0.56), (0.76, 0.6), (1, 0.44), (1, 0.16), (0.76, 0), (0.24, 0), (0, 0.16)]]
        case "6": [[(1, 0.86), (0.76, 1), (0.24, 1), (0, 0.84), (0, 0.16), (0.24, 0), (0.76, 0), (1, 0.16),
                    (1, 0.42), (0.76, 0.57), (0, 0.57)]]
        case "7": [[(0, 1), (1, 1), (1, 0.84), (0.36, 0)]]
        case "8": [[(0.24, 0.53), (0, 0.68), (0, 0.86), (0.24, 1), (0.76, 1), (1, 0.86), (1, 0.68), (0.76, 0.53),
                    (1, 0.38), (1, 0.16), (0.76, 0), (0.24, 0), (0, 0.16), (0, 0.38), (0.24, 0.53), (0.76, 0.53)]]
        case "9": [[(0, 0.14), (0.24, 0), (0.76, 0), (1, 0.16), (1, 0.84), (0.76, 1), (0.24, 1), (0, 0.84),
                    (0, 0.58), (0.24, 0.43), (1, 0.43)]]
        case "A": [[(0, 0), (0, 0.7), (0.34, 1), (0.66, 1), (1, 0.7), (1, 0)], [(0, 0.34), (1, 0.34)]]
        case "C": [[(1, 0.8), (1, 0.84), (0.76, 1), (0.24, 1), (0, 0.84), (0, 0.16), (0.24, 0), (0.76, 0), (1, 0.16), (1, 0.2)]]
        case "D": [[(0, 0), (0, 1), (0.7, 1), (1, 0.78), (1, 0.22), (0.7, 0), (0, 0)]]
        case "E": [[(1, 1), (0, 1), (0, 0), (1, 0)], [(0, 0.52), (0.78, 0.52)]]
        case "F": [[(1, 1), (0, 1), (0, 0)], [(0, 0.52), (0.78, 0.52)]]
        case "H": [[(0, 0), (0, 1)], [(1, 0), (1, 1)], [(0, 0.5), (1, 0.5)]]
        case "I": [[(0.12, 1), (0.88, 1)], [(0.5, 1), (0.5, 0)], [(0.12, 0), (0.88, 0)]]
        case "J": [[(0.5, 1), (1, 1)], [(0.78, 1), (0.78, 0.18), (0.56, 0), (0.2, 0), (0, 0.18)]]
        case "L": [[(0, 1), (0, 0), (1, 0)]]
        case "N": [[(0, 0), (0, 1)], [(0, 0.86), (1, 0.14)], [(1, 0), (1, 1)]]
        case "P": [[(0, 0), (0, 1), (0.76, 1), (1, 0.86), (1, 0.62), (0.76, 0.48), (0, 0.48)]]
        case "R": [[(0, 0), (0, 1), (0.76, 1), (1, 0.86), (1, 0.62), (0.76, 0.48), (0, 0.48)], [(0.5, 0.48), (1, 0)]]
        case "S": [[(1, 0.84), (0.76, 1), (0.24, 1), (0, 0.84), (0, 0.68), (0.24, 0.54), (0.76, 0.48), (1, 0.34),
                    (1, 0.16), (0.76, 0), (0.24, 0), (0, 0.16)]]
        case "T": [[(0, 1), (1, 1)], [(0.5, 1), (0.5, 0)]]
        case "U": [[(0, 1), (0, 0.16), (0.24, 0), (0.76, 0), (1, 0.16), (1, 1)]]
        case "-": [[(0.1, 0.48), (0.9, 0.48)]]
        case "\u{2162}": [[(0, 1), (1, 1)], [(0, 0), (1, 0)], [(0.12, 1), (0.12, 0)], [(0.5, 1), (0.5, 0)], [(0.88, 1), (0.88, 0)]]
        default: []
        }
    }

    /// Lit dots of one character. Heavy numbers have thinner horizontals, which
    /// keeps the counters of 6, 8 and 9 open.
    static func dots(_ character: Character, columns: Int, rows: Int, brush: (width: Int, height: Int),
                     footed: Bool) -> Set<[Int]> {
        var lit = Set<[Int]>()
        let width = CGFloat(columns - brush.width), height = CGFloat(rows - brush.height)
        for path in strokes(character, footed: footed) {
            for (from, to) in zip(path, path.dropFirst()) {
                let start = CGPoint(x: from.0 * width, y: from.1 * height)
                let end = CGPoint(x: to.0 * width, y: to.1 * height)
                let steps = max(1, Int((max(abs(end.x - start.x), abs(end.y - start.y)) * 2).rounded(.up)))
                for step in 0...steps {
                    let t = CGFloat(step) / CGFloat(steps)
                    let column = Int((start.x + (end.x - start.x) * t).rounded())
                    let row = Int((start.y + (end.y - start.y) * t).rounded())
                    for x in column..<column + brush.width { for y in row..<row + brush.height { lit.insert([x, y]) } }
                }
            }
        }
        return lit
    }
}
#endif
