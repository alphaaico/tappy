import SwiftUI

/// White space, one strong blue, solid black and big rounded tiles.
enum Look {
    static let blue = Color(hex: 0x0057FF), sky = Color(hex: 0x4D8DFF), mint = Color(hex: 0xBFD6FF)
    static let page = Color(hex: 0xFFFFFF), tile = Color(hex: 0xF3F3F5), raised = Color(hex: 0xFFFFFF)
    static let black = Color(hex: 0x000000), pale = Color(hex: 0xD6E4FF)
    static let ink = Color(hex: 0x0A0A0C), text2 = Color(hex: 0x4A4D55), text3 = Color(hex: 0x666A73)
    static let accent = Color(hex: 0x0057FF)
    static let ok = Color(hex: 0x0B7A4B), warn = Color(hex: 0xA85400)
    static let line = Color(hex: 0x0A0A0C).opacity(0.09)
}
extension View {
    /// A big rounded tile in one flat colour.
    func tile(_ color: Color = Look.tile, _ radius: CGFloat = 26) -> some View { background(color, in: RoundedRectangle(cornerRadius: radius, style: .continuous)) }

    /// For the helper that floats over other windows.
    func floating(_ radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(Look.page, in: shape).overlay(shape.strokeBorder(Look.line)).shadow(color: .black.opacity(0.18), radius: 16, y: 7)
    }
    /// The bar: the same blue in light and dark, with a hint of what's behind it.
    func blueGlass(_ radius: CGFloat) -> some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        return background(shape.fill(Look.blue.opacity(0.92))).glassEffect(.clear, in: shape)
            .overlay(shape.strokeBorder(.white.opacity(0.2)).allowsHitTesting(false))
            .shadow(color: Color(hex: 0x002A80).opacity(0.28), radius: 14, y: 6)
            .environment(\.colorScheme, .dark)
    }
}

/// A thin line icon in a round button shape.
struct Dot: View {
    let icon: String
    var size: CGFloat = 40, ink: Color = Look.blue, fill: Color = .white
    var body: some View {
        Image(systemName: icon).font(.system(size: size * 0.42, weight: .regular)).foregroundStyle(ink).frame(width: size, height: size).background(fill, in: Circle()).accessibilityHidden(true)
    }
}

extension Color {
    init(hex: UInt32) { self.init(.sRGB, red: Double(hex >> 16 & 255) / 255, green: Double(hex >> 8 & 255) / 255, blue: Double(hex & 255) / 255) }
}

/// The one Tappy mark, as it is in the menu bar, white on a black tile.
struct Badge: View {
    var size: CGFloat = 30
    var body: some View {
        Glyph(color: .white).frame(width: size * 0.66, height: size * 0.66).frame(width: size, height: size)
            .background(.black, in: RoundedRectangle(cornerRadius: size * 0.2237, style: .continuous)).accessibilityHidden(true)
    }
}

/// Alpha AI Research's logo.
struct MakerLogo: View {
    static let image = NSImage(contentsOf: Resources.url("AlphaAIResearch.png")) ?? NSImage()
    var body: some View {
        Image(nsImage: Self.image).renderingMode(.template).resizable().interpolation(.high).scaledToFit().foregroundStyle(Look.ink).accessibilityLabel("Alpha AI Research")
    }
}

/// Tappy's mark: a tap, its ripple and the sound of a voice.
struct Glyph: View {
    var color: Color = .black
    var body: some View {
        Canvas { context, size in
            let s = min(size.width, size.height) / 100, tap = CGPoint(x: 29 * s, y: 55 * s)
            let black = GraphicsContext.Shading.color(color)
            context.fill(Path(ellipseIn: CGRect(x: tap.x - 10 * s, y: tap.y - 10 * s, width: 20 * s, height: 20 * s)), with: black)
            var ripple = Path(); ripple.addArc(center: tap, radius: 24 * s, startAngle: .degrees(155), endAngle: .degrees(25), clockwise: false)
            context.stroke(ripple, with: black, style: StrokeStyle(lineWidth: 8.5 * s, lineCap: .round))
            for (x, h) in [(67.0, 28.0), (80.5, 62), (94, 28)] {
                context.fill(Path(roundedRect: CGRect(x: (x - 4.5) * s, y: (50 - h / 2) * s, width: 9 * s, height: h * s), cornerRadius: 4.5 * s), with: black)
            }
        }.aspectRatio(1, contentMode: .fit)
    }
}

/// The user's voice, as the sound bars from the logo.
struct Wave: View {
    var level: Double
    private static let shape = [0.34, 0.6, 0.45, 0.8, 1, 0.72, 0.9, 0.5, 0.62, 0.3]
    var body: some View {
        TimelineView(.animation) { timeline in
            Canvas { context, size in
                let t = timeline.date.timeIntervalSinceReferenceDate, count = Self.shape.count
                let step = size.width / CGFloat(count), width = step * 0.56
                for i in 0..<count {
                    let sway = 0.72 + 0.28 * sin(t * 7 + Double(i) * 1.9), rest = 0.13 + 0.05 * sin(t * 2.6 + Double(i) * 0.7)
                    let height = max(width, size.height * min(1, rest + level * Self.shape[i] * sway))
                    let bar = CGRect(x: step * CGFloat(i) + (step - width) / 2, y: (size.height - height) / 2, width: width, height: height)
                    context.fill(Path(roundedRect: bar, cornerRadius: width / 2),
                                 with: .linearGradient(Gradient(colors: [.white, Color(hex: 0xBFE3FF)]), startPoint: bar.origin, endPoint: CGPoint(x: bar.minX, y: bar.maxY)))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

struct Spinner: View {
    var body: some View {
        TimelineView(.animation) { timeline in
            let t = timeline.date.timeIntervalSinceReferenceDate
            HStack(spacing: 5) {
                ForEach(0..<3, id: \.self) { i in
                    Circle().fill(.white).frame(width: 6, height: 6)
                        .opacity(0.3 + 0.7 * max(0, sin(t * 4 - Double(i) * 0.8)))
                }
            }
        }
        .accessibilityHidden(true)
    }
}

struct MainButton: ButtonStyle {
    var quiet = false
    /// Quiet buttons are white on a grey tile and grey on the white page.
    var onPage = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13.5, weight: .medium))
            .padding(.horizontal, 17).frame(minHeight: 34)
            .foregroundStyle(quiet ? AnyShapeStyle(Look.ink) : AnyShapeStyle(.white))
            .background(quiet ? (onPage ? Look.tile : Look.raised) : Look.blue, in: Capsule())
            .opacity(enabled ? (configuration.isPressed ? 0.75 : 1) : 0.45)
            .contentShape(Capsule())
    }
}

/// A menu of choices as a small pale capsule.
struct Choice<Value: Hashable>: View {
    let title: String
    @Binding var value: Value
    let options: [(name: String, value: Value)]
    var body: some View {
        Menu {
            Picker(title, selection: $value) { ForEach(options, id: \.value) { Text($0.name).tag($0.value) } }.pickerStyle(.inline).labelsHidden()
        } label: {
            HStack(spacing: 7) {
                Text(options.first { $0.value == value }?.name ?? "").font(.system(size: 13, weight: .medium)).lineLimit(1)
                Image(systemName: "chevron.up.chevron.down").font(.system(size: 9, weight: .bold)).foregroundStyle(Look.text3)
            }
            .foregroundStyle(Look.ink).padding(.horizontal, 14).frame(height: 34)
            .background(Look.raised, in: Capsule()).contentShape(Capsule())
        }
        .menuStyle(.button).buttonStyle(.plain).menuIndicator(.hidden).fixedSize()
        .accessibilityLabel(title).accessibilityValue(options.first { $0.value == value }?.name ?? "")
    }
}
