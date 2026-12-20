import AppKit

@MainActor
extension MenuBarIconStyle {
    var title: String {
        switch self {
        case .current: "当前图标"
        case .applicationMark: "应用图标（无边框）"
        case .framedApplicationMark: "应用图标（含边框）"
        case .openFrame: "跃出（AG2）"
        case .invisible: "隐形"
        }
    }

    var statusItemLength: CGFloat {
        self == .invisible ? 10 : NSStatusItem.squareLength
    }

    var image: NSImage? {
        switch self {
        case .current: Self.branchImage
        case .applicationMark: Self.arrowImage
        case .framedApplicationMark: Self.framedImage
        case .openFrame: Self.openFrameImage
        case .invisible: nil
        }
    }

    private static let branchImage: NSImage? = {
        let image = NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: "Openly")
        image?.isTemplate = true
        return image
    }()

    private static let arrowImage = makeApplicationImage(framed: false)
    private static let framedImage = makeApplicationImage(framed: true)

    private static let openFrameImage: NSImage = {
        let image = NSImage(size: NSSize(width: 18, height: 18), flipped: true) { _ in
            NSColor.black.setStroke()
            let frame = NSBezierPath()
            frame.move(to: NSPoint(x: 7, y: 2.5))
            frame.line(to: NSPoint(x: 5, y: 2.5))
            frame.curve(to: NSPoint(x: 2.5, y: 5), controlPoint1: NSPoint(x: 3.4, y: 2.5),
                        controlPoint2: NSPoint(x: 2.5, y: 3.4))
            frame.line(to: NSPoint(x: 2.5, y: 13))
            frame.curve(to: NSPoint(x: 5, y: 15.5), controlPoint1: NSPoint(x: 2.5, y: 14.6),
                        controlPoint2: NSPoint(x: 3.4, y: 15.5))
            frame.line(to: NSPoint(x: 13, y: 15.5))
            frame.curve(to: NSPoint(x: 15.5, y: 13), controlPoint1: NSPoint(x: 14.6, y: 15.5),
                        controlPoint2: NSPoint(x: 15.5, y: 14.6))
            frame.line(to: NSPoint(x: 15.5, y: 11))
            frame.lineCapStyle = .round
            frame.lineWidth = 1.75
            frame.stroke()

            let arrow = NSBezierPath()
            arrow.move(to: NSPoint(x: 7, y: 11))
            arrow.line(to: NSPoint(x: 15.5, y: 2.5))
            arrow.move(to: NSPoint(x: 10.5, y: 2.5))
            arrow.line(to: NSPoint(x: 15.5, y: 2.5))
            arrow.line(to: NSPoint(x: 15.5, y: 7.5))
            arrow.lineWidth = 2
            arrow.lineCapStyle = .round
            arrow.lineJoinStyle = .round
            arrow.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Openly"
        return image
    }()

    private static func makeApplicationImage(framed: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: true) { _ in
            NSColor.black.setStroke()
            if framed {
                let border = NSBezierPath(
                    roundedRect: NSRect(x: 1.5, y: 1.5, width: 13, height: 13),
                    xRadius: 3.3, yRadius: 3.3
                )
                border.lineWidth = 1.65
                border.stroke()
            }

            let inset: CGFloat = framed ? 5.9 : 3
            let edge = 16 - inset
            let path = NSBezierPath()
            path.move(to: NSPoint(x: inset, y: edge))
            path.line(to: NSPoint(x: edge, y: inset))
            path.move(to: NSPoint(x: inset + (edge - inset) * 0.15, y: inset))
            path.line(to: NSPoint(x: edge, y: inset))
            path.line(to: NSPoint(x: edge, y: edge - (edge - inset) * 0.15))
            path.lineWidth = framed ? 1.6 : 2.5
            path.lineCapStyle = .round
            path.lineJoinStyle = .round
            path.stroke()
            return true
        }
        image.isTemplate = true
        image.accessibilityDescription = "Openly"
        return image
    }
}
