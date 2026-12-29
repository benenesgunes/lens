import Foundation

struct FileShelf {
    private(set) var files: [URL] = []

    mutating func add(_ urls: [URL]) {
        var known = Set(files.map(\.path))
        let additions = urls.filter { $0.isFileURL && known.insert($0.path).inserted }
        files.insert(contentsOf: additions, at: 0)
    }

    mutating func remove(_ file: URL) {
        files.removeAll { $0 == file }
    }

    mutating func clear() {
        files.removeAll()
    }
}

struct NotchLayout {
    let topCenter: CGPoint
    let cameraWidth: CGFloat
    let barHeight: CGFloat

    init(screen: CGRect, inset: CGFloat, left: CGRect?, right: CGRect?) {
        if let left, let right, inset > 0, right.minX > left.maxX {
            cameraWidth = right.minX - left.maxX
            topCenter = CGPoint(x: left.maxX + cameraWidth / 2, y: screen.maxY)
            barHeight = inset
        } else {
            cameraWidth = 24
            topCenter = CGPoint(x: screen.midX, y: screen.maxY)
            barHeight = 24
        }
    }

    var compact: CGRect { frame(width: cameraWidth + 84, height: barHeight) }
    var headerHeight: CGFloat { max(40, barHeight) }
    // Three 32-point targets, two 6-point gaps and 12-point insets on both sides.
    var expanded: CGRect { frame(width: max(424, cameraWidth + 2 * 132), height: headerHeight + 220) }
    var approach: CGRect { frame(width: expanded.width, height: barHeight + 120) }

    private func frame(width: CGFloat, height: CGFloat) -> CGRect {
        CGRect(x: topCenter.x - width / 2, y: topCenter.y - height,
               width: width, height: height).integral
    }
}
