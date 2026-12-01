import SwiftUI

enum InkType {
    static let pageTitle = Font.system(size: 27, weight: .heavy)
    static let section = Font.system(size: 17, weight: .bold)
    static let row = Font.system(size: 14, weight: .semibold)
    static let label = Font.system(size: 12, weight: .medium)
    static let data = Font.system(size: 14, weight: .semibold).monospacedDigit()

    static func figure(_ size: CGFloat) -> Font {
        .custom("DINAlternate-Bold", fixedSize: size).monospacedDigit()
    }
}

private struct InkFrame: Shape {
    func path(in rect: CGRect) -> Path {
        let cut = min(10, rect.width / 2, rect.height / 2)
        return Path { path in
            path.move(to: rect.origin)
            path.addLine(to: CGPoint(x: rect.maxX - cut, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.minY + cut))
            path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
            path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
            path.closeSubpath()
        }
    }
}

extension View {
    func inkPanel() -> some View {
        background { InkFrame().fill(QuotaInk.inset) }
            .overlay {
                InkFrame().stroke(QuotaInk.rule, lineWidth: 1).allowsHitTesting(false).accessibilityHidden(true)
            }
    }
}

struct InkWordmark: View {
    var body: some View {
        Text(verbatim: "VibeToken")
            .font(.custom("DINCondensed-Bold", fixedSize: 25)).italic()
            .foregroundStyle(QuotaInk.paper)
            .padding(.horizontal, 12).padding(.vertical, 2)
            .background { InkFrame().fill(QuotaInk.text) }
            .fixedSize()
    }
}

/// Printed dots taper into the gutter and occupy only the empty corner of the feature panel.
struct InkScreenTone: View {
    var body: some View {
        Canvas { context, size in
            var dots = Path()
            for column in 0..<13 {
                for row in 0...column {
                    let radius = 0.45 + CGFloat(column - row) * 0.075
                    let x = size.width - 3 - CGFloat(12 - column) * 4
                    let y = size.height - 3 - CGFloat(row) * 4
                    dots.addEllipse(in: CGRect(x: x - radius, y: y - radius, width: radius * 2, height: radius * 2))
                }
            }
            context.fill(dots, with: .color(QuotaInk.rule))
        }
        .frame(width: 54, height: 54).accessibilityHidden(true).allowsHitTesting(false)
    }
}

struct InkMeterStyle: ProgressViewStyle {
    var color: Color

    func makeBody(configuration: Configuration) -> some View {
        GeometryReader { geometry in
            Rectangle().fill(QuotaInk.rail)
                .overlay(alignment: .leading) {
                    Rectangle().fill(color)
                        .frame(width: geometry.size.width * min(1, max(0, configuration.fractionCompleted ?? 0)))
                }
        }.frame(height: 5)
    }
}
