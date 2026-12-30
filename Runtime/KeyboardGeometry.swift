import Foundation

// Header hit targets remain finger-sized even at the smallest key scale.
// Every drawn key and touch rect derives from this one layout in flipped points.
struct KeyboardGeometry {
    enum Grip { case left, move, right }
    static let defaultWidth: CGFloat = 772
    static let minWidth: CGFloat = 400
    static let header: CGFloat = 48
    static let grip: CGFloat = 56
    static let slope: CGFloat = (752 * 343.1 / 821 + 10) / defaultWidth
    let width: CGFloat
    var zoom: CGFloat { width / Self.defaultWidth }
    var unit: CGFloat { 752 * zoom / 821 }
    var height: CGFloat { ceil(Self.header + width * Self.slope) }
    var size: CGSize { CGSize(width: width, height: height) }
    var top: CGRect { CGRect(x: 0, y: 0, width: width, height: Self.header) }
    // V34 centered the 44 x 5 mark nine points above the tray. Enlarging
    // the touch target must never add visible space or change that silhouette.
    var mark: CGRect {
        let z = min(zoom, Self.header / 11.5)
        return CGRect(x: width / 2 - 22 * z, y: Self.header - 11.5 * z,
                      width: 44 * z, height: 5 * z)
    }
    var tray: CGRect {
        let w = 822 * unit
        return CGRect(x: (width - w) / 2, y: Self.header, width: w, height: 343.1 * unit)
    }
    func region(_ x: CGFloat) -> Grip {
        if x < Self.grip { return .left }
        if x >= width - Self.grip { return .right }
        return .move
    }
    static func clampedWidth(_ proposed: CGFloat, screen: CGRect) -> CGFloat {
        let limit = max(1, floor(min(screen.width, (screen.height - header) / slope)))
        let candidate = (proposed.isFinite && proposed > 0) ? proposed.rounded() : defaultWidth
        return min(limit, max(minWidth, candidate))
    }
    static func fit(width: CGFloat, origin: CGPoint?, screen: CGRect) -> CGRect {
        let layout = Self(width: clampedWidth(width, screen: screen))
        let x = origin?.x ?? .nan
        let y = origin?.y ?? .nan
        let px = x.isFinite ? x : screen.midX - layout.width / 2
        let py = y.isFinite ? y : screen.minY + 12
        return CGRect(x: max(screen.minX, min(screen.maxX - layout.width, px.rounded())),
                      y: max(screen.minY, min(screen.maxY - layout.height, py.rounded())),
                      width: layout.width, height: layout.height)
    }
    static func drag(_ grip: Grip, start: CGRect, delta: CGPoint, screen: CGRect) -> CGRect {
        if grip == .move {
            return fit(width: start.width, origin: CGPoint(x: start.minX + delta.x, y: start.minY + delta.y), screen: screen)
        }
        // Pin the lower opposite corner. Project the drag on the resize diagonal.
        let dx = grip == .left ? -delta.x : delta.x
        let amount = (dx + slope * delta.y) / (1 + slope * slope)
        let availableWidth = grip == .left ? start.maxX - screen.minX : screen.maxX - start.minX
        let availableHeight = screen.maxY - start.minY
        let available = CGRect(x: 0, y: 0, width: availableWidth, height: availableHeight)
        let width = clampedWidth(max(1, start.width + amount), screen: available)
        let x = grip == .left ? start.maxX - width : start.minX
        return fit(width: width, origin: CGPoint(x: x, y: start.minY), screen: screen)
    }
    static func centeredSize(_ proposed: CGFloat, frame: CGRect, screen: CGRect) -> CGRect {
        let width = clampedWidth(proposed, screen: screen)
        return fit(width: width, origin: CGPoint(x: frame.midX - width / 2, y: frame.minY), screen: screen)
    }
    static func resetSize(_ frame: CGRect, screen: CGRect) -> CGRect {
        centeredSize(defaultWidth, frame: frame, screen: screen)
    }
}
