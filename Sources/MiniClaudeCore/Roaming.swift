import CoreGraphics
import Foundation

/// A corner of one screen's visible area (excludes menu bar and Dock).
public struct Corner: Equatable {
    public var screen: CGRect
    public var right: Bool
    public var top: Bool

    public init(screen: CGRect, right: Bool, top: Bool) {
        self.screen = screen; self.right = right; self.top = top
    }

    public func origin(for size: CGSize, margin: CGFloat = 16) -> CGPoint {
        CGPoint(x: right ? screen.maxX - size.width - margin : screen.minX + margin,
                y: top ? screen.maxY - size.height - margin : screen.minY + margin)
    }
}

public func allCorners(_ screens: [CGRect]) -> [Corner] {
    screens.flatMap { s in [false, true].flatMap { r in [false, true].map { t in Corner(screen: s, right: r, top: t) } } }
}

public func nearestCorner(to p: CGPoint, size: CGSize, screens: [CGRect]) -> Corner? {
    allCorners(screens).min { a, b in
        let pa = a.origin(for: size), pb = b.origin(for: size)
        return hypot(pa.x - p.x, pa.y - p.y) < hypot(pb.x - p.x, pb.y - p.y)
    }
}

/// Keeps a pinned widget fully on whichever screen holds most of it (screens can be unplugged).
public func clamp(_ origin: CGPoint, size: CGSize, screens: [CGRect]) -> CGPoint {
    let rect = CGRect(origin: origin, size: size)
    guard let s = screens.max(by: { a, b in
        let ia = a.intersection(rect), ib = b.intersection(rect)
        return (ia.isNull ? 0 : ia.width * ia.height) < (ib.isNull ? 0 : ib.width * ib.height)
    }) else { return origin }
    let target = s.intersects(rect) ? s : screens[0]
    return CGPoint(x: min(max(origin.x, target.minX), target.maxX - size.width),
                   y: min(max(origin.y, target.minY), target.maxY - size.height))
}

/// Which mini (0-based) sits under x in the widget's row of fixed-width cells, or nil for padding or gaps.
public func cellIndex(atX x: CGFloat, padding: CGFloat, cell: CGFloat, spacing: CGFloat, count: Int) -> Int? {
    let local = x - padding
    guard local >= 0 else { return nil }
    let i = Int(local / (cell + spacing))
    guard i < count, local - CGFloat(i) * (cell + spacing) <= cell else { return nil }
    return i
}
