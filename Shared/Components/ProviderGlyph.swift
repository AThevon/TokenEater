import SwiftUI
import AppKit

/// The provider marks.
///
/// Neither Anthropic nor OpenAI licenses its logo for this. Anthropic's
/// trademark guidelines permit their marks only in material they approve
/// beforehand, with no nominative carve-out, and OpenAI's brand kit forbids
/// anything that suggests endorsement. Using one official logo and not the
/// other would also break the symmetry the whole provider design rests on, so
/// the app draws its own.
///
/// One construction, not two logos: a 24-unit grid, a 9.6-unit outer radius, a
/// 2-unit stroke, round joins. What separates the providers is the order of
/// symmetry, eight for Claude's burst, six for OpenAI's rosette and two for
/// GitHub Copilot's tandem rings. A further provider is another order on the
/// same grid rather than a new asset to negotiate.
///
/// Strokes rather than fills on purpose: these render small, and a filled
/// shape at 12 points loses its interior detail while a stroked one thins
/// evenly. The line width scales with the glyph and has a floor, the way SF
/// Symbols hold their optical weight.
///
/// Deliberately not SF Symbols. `sparkle` described a mood, and `terminal`
/// described Codex the CLI rather than OpenAI the provider.
struct ProviderGlyph: View {
    let provider: MetricProvider
    var size: CGFloat = 16

    var body: some View {
        Group {
            // The shape is declared by the provider's descriptor. An id no
            // descriptor knows draws a plain ring on the same grid: a mark
            // that belongs to nobody rather than another provider's.
            ProviderGlyphMark(glyph: ProviderRegistry.descriptor(for: provider)?.glyph, size: size)
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }
}

/// A glyph drawn from its shape alone, for the places that have no
/// registered provider to look up: the widget, which reads the mark from
/// `providers-index.json`, and the guided screen's preview of a source not
/// added yet.
struct ProviderGlyphMark: View {
    let glyph: ProviderGlyphShape?
    var size: CGFloat = 16

    var body: some View {
        Group {
            switch glyph {
            case .asterisk:
                AsteriskGlyph()
                    .stroke(style: StrokeStyle(lineWidth: lineWidth(2.1, floor: 1.0), lineCap: .round))
            case .rosette:
                RosetteGlyph()
                    .stroke(lineWidth: lineWidth(1.9, floor: 1.2))
            case .tandem:
                TandemGlyph()
                    .stroke(lineWidth: lineWidth(2.0, floor: 1.1))
            case .twins:
                TwinsGlyph()
                    .stroke(style: StrokeStyle(lineWidth: lineWidth(2.0, floor: 1.0), lineCap: .round))
            case .symbol(let name):
                Image(systemName: name)
                    .resizable()
                    .scaledToFit()
                    .fontWeight(.semibold)
                    .padding(size * 1.6 / 24)
            case .image:
                if let image = ProviderGlyphImages.image(for: glyph) {
                    Image(nsImage: image)
                        .resizable()
                        .renderingMode(.template)
                        .interpolation(.high)
                        .scaledToFit()
                        .padding(size * 1.6 / 24)
                } else {
                    ring
                }
            case .initial(let letter):
                ZStack {
                    ring
                    Text(letter)
                        .font(.system(size: size * 0.5, weight: .bold, design: .rounded))
                        .minimumScaleFactor(0.5)
                        .lineLimit(1)
                }
            case nil:
                ring
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
    }

    private var ring: some View {
        Circle()
            .inset(by: size * 2.4 / 24)
            .stroke(lineWidth: lineWidth(2.0, floor: 1.0))
    }

    private func lineWidth(_ units: CGFloat, floor: CGFloat) -> CGFloat {
        max(floor, size * units / 24)
    }
}

/// The pictures of custom sources' marks, loaded once per file. A picture
/// is re-encoded under a new name whenever it changes, so a file name never
/// needs reloading.
enum ProviderGlyphImages {
    private static let lock = NSLock()
    private static var cache: [String: NSImage] = [:]

    static func image(for glyph: ProviderGlyphShape?) -> NSImage? {
        guard case .image(let file) = glyph, let url = glyph?.imageURL else { return nil }
        lock.lock()
        defer { lock.unlock() }
        if let cached = cache[file] { return cached }
        guard let image = NSImage(contentsOf: url) else { return nil }
        image.isTemplate = true
        cache[file] = image
        return image
    }
}

/// Claude: three strokes through the centre, eight-fold symmetry counting the
/// implied axes. An asterisk belongs to typography rather than to a company,
/// which is exactly why it is safe to use here.
struct AsteriskGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let unit = min(rect.width, rect.height) / 24
        let centre = CGPoint(x: rect.midX, y: rect.midY)
        var path = Path()
        for degrees in [-90.0, -30.0, 30.0] {
            let angle = degrees * .pi / 180
            let dx = cos(angle) * 9.6 * unit
            let dy = sin(angle) * 9.6 * unit
            path.move(to: CGPoint(x: centre.x - dx, y: centre.y - dy))
            path.addLine(to: CGPoint(x: centre.x + dx, y: centre.y + dy))
        }
        return path
    }
}

/// OpenAI: three ellipses at sixty degrees, so six-fold symmetry. It keeps the
/// symmetry of the official mark, which is the recognisable part, and not its
/// interlace, which is the part that would read as a redraw.
struct RosetteGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let unit = min(rect.width, rect.height) / 24
        let centre = CGPoint(x: rect.midX, y: rect.midY)
        // Flatter ellipses (ry around 3.7) make three crossed orbits, which reads
        // as an atom and, at this stroke weight, as a well-known JavaScript
        // logo. Opening them to ry 5.4 turns the crossings into six lobes
        // around a hexagonal void, which is the rosette we actually want, and
        // it still holds at 13 points where the flatter version muddied.
        let bounds = CGRect(
            x: centre.x - 9.2 * unit, y: centre.y - 5.4 * unit,
            width: 18.4 * unit, height: 10.8 * unit
        )
        var path = Path()
        for index in 0..<3 {
            let rotation = CGAffineTransform(translationX: -centre.x, y: -centre.y)
                .concatenating(CGAffineTransform(rotationAngle: Double(index) * .pi / 3))
                .concatenating(CGAffineTransform(translationX: centre.x, y: centre.y))
            path.addPath(Path(ellipseIn: bounds).applying(rotation))
        }
        return path
    }
}

/// GitHub Copilot: two rings side by side, overlapping, so two-fold
/// symmetry: the pilot's seat and the one next to it. Same grid, same
/// 9.6-unit reach and the same stroke as the other marks, and nothing of
/// GitHub's own logo (no face, no goggles, no octocat).
struct TandemGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let unit = min(rect.width, rect.height) / 24
        let centre = CGPoint(x: rect.midX, y: rect.midY)
        // Radius 5.6 at 4 units either side: the rings reach 9.6 like the
        // other marks, and overlap by a third, which still reads as two
        // rings (not one oval) at 12 points.
        let radius = 5.6 * unit
        var path = Path()
        for side in [-1.0, 1.0] {
            let x = centre.x + side * 4.0 * unit
            path.addEllipse(in: CGRect(x: x - radius, y: centre.y - radius, width: radius * 2, height: radius * 2))
        }
        return path
    }
}

/// Gemini: the zodiac sign of the twins, two pillars between two arcs, so
/// two-fold symmetry. Like the asterisk, the sign belongs to typography
/// rather than to a company, and it keeps clear of Google's own sparkle.
struct TwinsGlyph: Shape {
    func path(in rect: CGRect) -> Path {
        let unit = min(rect.width, rect.height) / 24
        let centre = CGPoint(x: rect.midX, y: rect.midY)
        func point(_ x: CGFloat, _ y: CGFloat) -> CGPoint {
            CGPoint(x: centre.x + x * unit, y: centre.y + y * unit)
        }
        var path = Path()
        // The arcs bow towards the middle, the way the sign is drawn.
        path.move(to: point(-8.2, -8.4))
        path.addQuadCurve(to: point(8.2, -8.4), control: point(0, -5.0))
        path.move(to: point(-8.2, 8.4))
        path.addQuadCurve(to: point(8.2, 8.4), control: point(0, 5.0))
        // The pillars meet the arcs where they pass over them.
        for x in [-3.6, 3.6] as [CGFloat] {
            path.move(to: point(x, -7.0))
            path.addLine(to: point(x, 7.0))
        }
        return path
    }
}
