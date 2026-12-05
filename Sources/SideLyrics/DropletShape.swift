import AppKit

/// Outline of the overlay's hover background: a rounded rectangle that merges with a nearby
/// screen edge the way a drop merges with a wet surface. Approaching, the whole facing side
/// stretches out towards the edge and meets it along its full length at once; touching, the
/// side is one with the edge and its two corners turn into the concave fillets (the meniscus)
/// of liquid clinging to a wall.
enum DropletShape {
    /// Distance from the body to the screen edge on each side; nil when out of reach.
    struct Gaps: Equatable {
        var left: CGFloat?, right: CGFloat?, bottom: CGFloat?, top: CGFloat?
    }

    /// How far the meniscus runs along the adjacent side and along the screen edge.
    static let meniscus: CGFloat = 28
    /// Gap at which the stretched side first touches the edge.
    private static let contact: CGFloat = 14

    /// - Parameters:
    ///   - stretching: let sides facing an open gap reach for the edge; off at rest, when
    ///     only a touching side is merged.
    ///   - reach: gap at which a side starts to stretch.
    static func path(body: CGRect, gaps: Gaps, stretching: Bool, radius: CGFloat, reach: CGFloat) -> CGPath {
        func counted(_ gap: CGFloat?) -> CGFloat? {
            guard let gap else { return nil }
            if gap <= 0.5 { return 0 }
            return stretching && gap < reach ? gap : nil
        }
        // Per side, in drawing order (counter-clockwise from the bottom-left corner).
        let gap = [counted(gaps.bottom), counted(gaps.right), counted(gaps.top), counted(gaps.left)]
        // How far each side has stretched out: nothing at `reach`, the whole gap from `contact` on.
        let stretch = gap.map { $0.map { $0 * smoothstep((reach - $0) / (reach - contact)) } ?? 0 }
        let body = CGRect(x: body.minX - stretch[3], y: body.minY - stretch[0],
                          width: body.width + stretch[1] + stretch[3], height: body.height + stretch[0] + stretch[2])
        // Each side travels `along` from its `origin` corner; `out` is its outward normal.
        let frames: [(origin: CGPoint, along: CGVector, out: CGVector, length: CGFloat)] = [
            (CGPoint(x: body.minX, y: body.minY), CGVector(dx: 1, dy: 0), CGVector(dx: 0, dy: -1), body.width),
            (CGPoint(x: body.maxX, y: body.minY), CGVector(dx: 0, dy: 1), CGVector(dx: 1, dy: 0), body.height),
            (CGPoint(x: body.maxX, y: body.maxY), CGVector(dx: -1, dy: 0), CGVector(dx: 0, dy: 1), body.width),
            (CGPoint(x: body.minX, y: body.maxY), CGVector(dx: 0, dy: -1), CGVector(dx: -1, dy: 0), body.height),
        ]
        // Per side, 0...1 from first contact to fully merged. The first half of the merge
        // squares the side's corners off, the second half turns them round into a meniscus.
        let merged = gap.map { $0.map { 1 - smoothstep($0 / contact) } ?? 0 }
        let cornerRadius = merged.map { radius * (1 - smoothstep($0 / 0.5)) }
        let turned = merged.map { smoothstep(($0 - 0.5) / 0.5) }
        func previous(_ i: Int) -> Int { (i + 3) % 4 }
        func next(_ i: Int) -> Int { (i + 1) % 4 }
        // A meniscus only forms towards a side that is not merging itself: two merged sides
        // meet in a plain square corner (the screen's own corner).
        func flareAtStart(_ i: Int) -> CGFloat { meniscus * turned[i] * (1 - turned[previous(i)]) }
        func flareAtEnd(_ i: Int) -> CGFloat { meniscus * turned[i] * (1 - turned[next(i)]) }
        /// Radius of the corner where side `i` begins.
        func radiusAtStart(_ i: Int) -> CGFloat { min(cornerRadius[i], cornerRadius[previous(i)]) }

        let path = CGMutablePath()
        for (i, frame) in frames.enumerated() {
            func point(_ s: CGFloat, _ n: CGFloat = 0) -> CGPoint {
                CGPoint(x: frame.origin.x + frame.along.dx * s + frame.out.dx * n,
                        y: frame.origin.y + frame.along.dy * s + frame.out.dy * n)
            }
            /// A meniscus between this side's line (the screen edge) and the adjacent side,
            /// around the corner at `s`: a fillet with the corner as its knee.
            func fillet(from start: CGPoint, to end: CGPoint, knee: CGPoint) {
                path.addCurve(to: end, control1: mix(start, knee, 0.6), control2: mix(end, knee, 0.6))
            }
            let length = frame.length
            // Where this side starts: after its corner arc, after the previous side's meniscus
            // (which ends on this side), or round the corner where its own meniscus begins.
            let lead = flareAtStart(i)
            let start = lead > 0 ? point(0, -lead) : point(max(radiusAtStart(i), flareAtEnd(previous(i))))
            if i == 0 { path.move(to: start) } else { path.addLine(to: start) }
            if lead > 0 { fillet(from: start, to: point(-lead), knee: point(0)) }

            let trail = flareAtEnd(i)
            if trail > 0 {
                path.addLine(to: point(length + trail))
                fillet(from: point(length + trail), to: point(length, -trail), knee: point(length))
                continue
            }
            // On to the corner, unless the next side's meniscus takes its place.
            let nextLead = flareAtStart(next(i)), radius = radiusAtStart(next(i))
            path.addLine(to: point(length - max(radius, nextLead)))
            guard nextLead == 0 else { continue }
            let corner = point(length)
            if radius > 0.01 {
                let after = frames[next(i)]
                path.addArc(tangent1End: corner, tangent2End: CGPoint(x: corner.x + after.along.dx * radius, y: corner.y + after.along.dy * radius),
                            radius: radius)
            } else {
                path.addLine(to: corner)
            }
        }
        path.closeSubpath()
        return path
    }

    private static func smoothstep(_ x: CGFloat) -> CGFloat {
        let t = min(max(x, 0), 1)
        return t * t * (3 - 2 * t)
    }

    private static func mix(_ a: CGPoint, _ b: CGPoint, _ t: CGFloat) -> CGPoint {
        CGPoint(x: a.x + (b.x - a.x) * t, y: a.y + (b.y - a.y) * t)
    }
}

/// Draws a `DropletShape` filling its (click-through) window.
final class DropletView: NSView {
    private let shape = CAShapeLayer()

    override init(frame: NSRect) {
        super.init(frame: frame)
        wantsLayer = true
        shape.lineWidth = 1
        layer?.addSublayer(shape)
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }

    func setColors(fill: NSColor, stroke: NSColor) {
        shape.fillColor = fill.cgColor
        shape.strokeColor = stroke.cgColor
    }

    func setPath(_ path: CGPath) {
        // No implicit animation: the shape has to track the window frame by frame.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        shape.frame = bounds
        shape.path = path
        CATransaction.commit()
    }
}
