import SwiftUI

enum KonturTheme {
    static let background = Color(red: 0.045, green: 0.047, blue: 0.069)
    static let surface = Color(red: 0.092, green: 0.094, blue: 0.131)
    static let raised = Color(red: 0.125, green: 0.125, blue: 0.174)
    static let line = Color.white.opacity(0.10)
    static let text = Color(red: 0.955, green: 0.957, blue: 0.99)
    static let muted = Color(red: 0.655, green: 0.66, blue: 0.73)
    static let accent = Color(red: 0.75, green: 0.68, blue: 1.0)
    static let accentInk = Color(red: 0.08, green: 0.052, blue: 0.17)
    static let green = Color(red: 0.56, green: 0.86, blue: 0.70)

    static func sizeLabel(_ bytes: Int64) -> String {
        ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }
}

struct KonturIconButton: View {
    let title: String
    let icon: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .frame(width: 44, height: 44)
                .background(KonturTheme.surface, in: RoundedRectangle(cornerRadius: 15))
                .overlay {
                    RoundedRectangle(cornerRadius: 15)
                        .strokeBorder(KonturTheme.line)
                }
        }
        .buttonStyle(.plain)
        .foregroundStyle(KonturTheme.text)
        .accessibilityLabel(title)
    }
}

struct KonturBadge: View {
    let text: String
    let icon: String

    var body: some View {
        Label(text, systemImage: icon)
            .font(.caption2.weight(.semibold))
            .monospacedDigit()
            .foregroundStyle(KonturTheme.muted)
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(KonturTheme.raised, in: RoundedRectangle(cornerRadius: 6))
    }
}

struct KonturPanel: ViewModifier {
    var cornerRadius: CGFloat = 22

    func body(content: Content) -> some View {
        content
            .background(KonturTheme.surface, in: RoundedRectangle(cornerRadius: cornerRadius))
            .overlay {
                RoundedRectangle(cornerRadius: cornerRadius)
                    .strokeBorder(KonturTheme.line)
                    .allowsHitTesting(false)
            }
    }
}

struct KonturNavigationBar: ViewModifier {
    let title: String
    var showsLargeTitle = true

    func body(content: Content) -> some View {
        content
            .navigationTitle(title)
            .navigationBarTitleDisplayMode(.inline)
            .toolbar(.visible, for: .navigationBar)
            .toolbarBackground(KonturTheme.background, for: .navigationBar)
            .toolbarBackground(.visible, for: .navigationBar)
            .toolbar {
                if showsLargeTitle {
                    ToolbarItem(placement: .principal) {
                        Color.clear
                            .frame(width: 1, height: 1)
                            .accessibilityHidden(true)
                    }
                }
            }
            .safeAreaInset(edge: .top, spacing: 0) {
                if showsLargeTitle {
                    Text(title)
                        .font(.largeTitle.weight(.bold))
                        .foregroundStyle(KonturTheme.text)
                        .frame(maxWidth: 720, alignment: .leading)
                        .padding(.horizontal, 18)
                        .frame(maxWidth: .infinity)
                        .padding(.top, 4)
                        .padding(.bottom, 12)
                        .background(KonturTheme.background)
                        .accessibilityAddTraits(.isHeader)
                        .accessibilityIdentifier("pageTitle")
                }
            }
    }
}

struct OrbitMark: View {
    let isCompact: Bool

    var body: some View {
        Canvas { context, size in
            let unit = min(size.width, size.height)
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let glow = CGRect(x: center.x - unit / 2, y: center.y - unit / 2, width: unit, height: unit)
            context.fill(
                Path(ellipseIn: glow),
                with: .radialGradient(
                    Gradient(colors: [KonturTheme.accent.opacity(isCompact ? 0.23 : 0.17), .clear]),
                    center: center,
                    startRadius: 0,
                    endRadius: unit / 2
                )
            )

            let angles: [Double] = isCompact ? [-32] : [-32, 32, 90]
            for (index, rotation) in angles.enumerated() {
                let orbit = Path(ellipseIn: CGRect(
                    x: -unit * 0.38, y: -unit * 0.136, width: unit * 0.76, height: unit * 0.272
                )).applying(
                    CGAffineTransform(rotationAngle: rotation * .pi / 180)
                        .concatenating(CGAffineTransform(translationX: center.x, y: center.y))
                )
                let opacity = isCompact ? 0.96 : [0.65, 0.32, 0.28][index]
                context.stroke(
                    orbit,
                    with: .color(KonturTheme.accent.opacity(opacity)),
                    style: StrokeStyle(lineWidth: isCompact ? 1.4 : 0.9, dash: index == 2 ? [2, 4] : [])
                )
            }

            let core = unit * (isCompact ? 0.13 : 0.135)
            context.fill(
                Path(ellipseIn: CGRect(x: center.x - core, y: center.y - core, width: core * 2, height: core * 2)),
                with: .radialGradient(
                    Gradient(colors: [.white, KonturTheme.accent, KonturTheme.accent.opacity(0.55)]),
                    center: CGPoint(x: center.x - core * 0.46, y: center.y - core * 0.55),
                    startRadius: 0,
                    endRadius: core * 2.2
                )
            )

            if !isCompact {
                let satellites = [
                    CGPoint(x: center.x + unit * 0.27, y: center.y - unit * 0.17),
                    CGPoint(x: center.x - unit * 0.16, y: center.y - unit * 0.22),
                    CGPoint(x: center.x + unit * 0.023, y: center.y + unit * 0.37)
                ]
                for (index, point) in satellites.enumerated() {
                    let radius: CGFloat = index == 0 ? 3 : 1.8
                    let rect = CGRect(x: point.x - radius, y: point.y - radius, width: radius * 2, height: radius * 2)
                    context.fill(Path(ellipseIn: rect), with: .color(index == 0 ? .white : KonturTheme.accent))
                }
            }
        }
        .accessibilityHidden(true)
    }
}
