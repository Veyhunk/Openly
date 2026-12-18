import AppKit

@MainActor
extension MenuBarIconStyle {
    var title: String {
        switch self {
        case .current: "当前图标"
        case .applicationMark: "应用图标（无边框）"
        case .framedApplicationMark: "应用图标（含边框）"
        }
    }

    var image: NSImage? {
        switch self {
        case .current: Self.branchImage
        case .applicationMark: Self.arrowImage
        case .framedApplicationMark: Self.framedImage
        }
    }

    private static let branchImage: NSImage? = {
        let image = NSImage(systemSymbolName: "arrow.triangle.branch", accessibilityDescription: "Openly")
        image?.isTemplate = true
        return image
    }()

    private static let arrowImage = makeApplicationImage(framed: false)
    private static let framedImage = makeApplicationImage(framed: true)

    private static func makeApplicationImage(framed: Bool) -> NSImage {
        let image = NSImage(size: NSSize(width: 16, height: 16), flipped: true) { _ in
            NSColor.black.setStroke()
            // OpenlyMark.svg foreground paths, fitted to the menu bar.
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
