import AppKit
import CoreText

final class LoomRevealMask: CAShapeLayer {
    override func action(forKey event: String) -> CAAction? { NSNull() }

    static func discrete(_ a: CAAnimation) -> CAAnimation {
        if let k = a as? CAKeyframeAnimation {
            k.calculationMode = .discrete
            k.timingFunctions = nil
            k.keyTimes = nil
        } else if let group = a as? CAAnimationGroup {
            group.animations?.forEach { _ = discrete($0) }
        }
        return a
    }
}

extension TextBox {
    func revealPaths(_ counts: [Int], origin: CGPoint, bounds: CGRect) -> [CGPath] {
        var bands: [(range: NSRange, rect: CGRect)] = []
        var top: CGFloat = 0
        let prefix = lines.count > 1 ? CGMutablePath() : nil
        var completed = 0
        var prefixEnd = 0
        func path(for count: Int) -> CGPath {
            guard count > 0 else { return CGMutablePath() }
            let copy = completed > 0 && count >= prefixEnd ? prefix?.mutableCopy() : nil
            let path = copy ?? CGMutablePath()
            let start = copy == nil ? 0 : completed
            for i in start..<lines.count {
                if i == bands.count {
                    var descent: CGFloat = 0, leading: CGFloat = 0
                    CTLineGetTypographicBounds(lines[i], nil, &descent, &leading)
                    let bottom = i == lines.count - 1 ? max(bounds.height, top) : origin.y + origins[i].y + descent + max(2, leading)
                    let rect = CGRect(x: 0, y: top, width: bounds.width, height: max(0, bottom - top))
                    bands.append((lineRange(i), rect))
                    top = bottom
                }
                let (range, rect) = bands[i]
                if count >= NSMaxRange(range) {
                    path.addRect(rect)
                    if i == completed, let prefix {
                        prefix.addRect(rect)
                        prefixEnd = max(prefixEnd, NSMaxRange(range))
                        completed += 1
                    }
                } else {
                    if count > range.location {
                        let width = origin.x + origins[i].x + CTLineGetOffsetForStringIndex(lines[i], count, nil)
                        path.addRect(CGRect(x: rect.origin.x, y: rect.origin.y, width: max(0, width), height: rect.height))
                    }
                    break
                }
            }
            return path
        }
        if let first = counts.first, let last = counts.last, first > last {
            return counts.reversed().map(path).reversed()
        }
        return counts.map(path)
    }
}
