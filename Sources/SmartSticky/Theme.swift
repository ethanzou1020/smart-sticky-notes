import AppKit
import SwiftUI

enum PaperTheme {
    struct Paper {
        let name: String
        let color: NSColor
    }

    static let papers: [Paper] = [
        Paper(name: "奶油黄", color: NSColor(srgbRed: 1.00, green: 0.945, blue: 0.72, alpha: 1)),
        Paper(name: "蜜桃", color: NSColor(srgbRed: 1.00, green: 0.885, blue: 0.79, alpha: 1)),
        Paper(name: "薄荷", color: NSColor(srgbRed: 0.86, green: 0.95, blue: 0.83, alpha: 1)),
        Paper(name: "天空", color: NSColor(srgbRed: 0.84, green: 0.92, blue: 1.00, alpha: 1)),
        Paper(name: "藕荷", color: NSColor(srgbRed: 0.92, green: 0.88, blue: 1.00, alpha: 1)),
        Paper(name: "玫瑰", color: NSColor(srgbRed: 1.00, green: 0.87, blue: 0.91, alpha: 1))
    ]

    static let ink = Color(red: 0.18, green: 0.15, blue: 0.10)
    static let mutedInk = Color(red: 0.38, green: 0.33, blue: 0.25)
    static let errorInk = Color(red: 0.69, green: 0.12, blue: 0.10)

    static func paper(_ index: Int) -> Paper {
        let count = papers.count
        let safeIndex = ((index % count) + count) % count
        return papers[safeIndex]
    }

    static func color(_ index: Int) -> Color {
        Color(nsColor: paper(index).color)
    }

    static func nsColor(_ index: Int) -> NSColor {
        paper(index).color
    }
}
