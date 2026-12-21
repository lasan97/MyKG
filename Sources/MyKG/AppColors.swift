import SwiftUI

let leaf = Color(nsColor: NSColor(name: nil) { appearance in
    appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
        ? NSColor(srgbRed: 0.47, green: 0.79, blue: 0.63, alpha: 1)
        : NSColor(srgbRed: 0.14, green: 0.39, blue: 0.28, alpha: 1)
})
let paper = Color(nsColor: .textBackgroundColor)

enum MemoStyle {
    static let ink = adaptive(light: 0.14, dark: 0.90)
    static let mutedInk = adaptive(light: 0.43, dark: 0.67)
    static let title = Font.system(size: 26, weight: .bold, design: .rounded)
    static let section = Font.system(size: 16, weight: .semibold)
    static let body = Font.system(size: 15)
    static let metadata = Font.system(size: 12)
    static let gap: CGFloat = 16
    static let inset: CGFloat = 20
    static let radius: CGFloat = 14
    static let canvas = Color(nsColor: .windowBackgroundColor)
    static let surface = Color(nsColor: .textBackgroundColor)
    static let subtle = Color.primary.opacity(0.035)
    static let border = Color.primary.opacity(0.13)

    private static func adaptive(light: CGFloat, dark: CGFloat) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            NSColor(white: appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light, alpha: 1)
        })
    }
}

enum MemoTone {
    case neutral, success, warning, failure
    var color: Color {
        switch self {
        case .neutral: return .secondary
        case .success: return leaf
        case .warning: return Color(nsColor: .systemOrange)
        case .failure: return Color(nsColor: .systemRed)
        }
    }
}

struct MemoStatus: View {
    let title: String
    let icon: String
    var tone: MemoTone = .neutral
    var detail: String? = nil

    var body: some View {
        HStack(alignment: .top, spacing: 9) {
            Image(systemName: icon).foregroundStyle(tone.color).frame(width: 18)
            VStack(alignment: .leading, spacing: 3) {
                Text(title).font(.system(size: 13, weight: .semibold))
                if let detail {
                    Text(detail).font(MemoStyle.metadata).foregroundStyle(.secondary)
                        .lineLimit(3).help(detail)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(12)
        .background(tone.color.opacity(0.065), in: RoundedRectangle(cornerRadius: 10))
        .accessibilityElement(children: .combine)
    }
}

struct MemoHeading: View {
    let title: String
    let subtitle: String
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(title).font(MemoStyle.title).accessibilityAddTraits(.isHeader)
            Text(subtitle).font(.callout).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

extension View {
    func notebookCard() -> some View {
        let shape = RoundedRectangle(cornerRadius: MemoStyle.radius, style: .continuous)
        return background(paper).clipShape(shape)
            .overlay { shape.strokeBorder(MemoStyle.border).allowsHitTesting(false) }
    }
}
