import AppKit

enum WindowManager {
    static func defaultFrame() -> NSRect {
        guard let screen = NSScreen.main else {
            return NSRect(x: 200, y: 200, width: 420, height: 720)
        }
        let vis = screen.visibleFrame
        let w: CGFloat = 420
        return NSRect(x: vis.maxX - w, y: vis.minY, width: w, height: vis.height)
    }
}
