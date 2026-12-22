import CoreLocation
import SwiftUI

enum Theme {
    static let background = Color(hex: 0x0B0F13)
    static let panel = Color(hex: 0x12171D)
    static let hairline = Color.white.opacity(0.09)
    static let secondary = Color(hex: 0x9AA6B2)
    static let accent = Color(hex: 0x8CC8E8)
    static let good = Color(hex: 0x3FB86B)
    static let caution = Color(hex: 0xE0A030)
    static let critical = Color(hex: 0xE5534B)
    static let series = Color(hex: 0x338CED)

    /// Three hues checked for colour-vision separation on `panel`. A text label always accompanies them.
    static func color(_ g: RadioTechnology.Generation?) -> Color {
        switch g {
        case .g5: Color(hex: 0x00A888)
        case .g4: Color(hex: 0x338CED)
        case .g3, .g2, .unknown: Color(hex: 0xE76624)
        case nil: Color(hex: 0x6B7682)
        }
    }
}

extension Color {
    init(hex: UInt32) {
        self.init(.sRGB, red: Double(hex >> 16 & 0xFF) / 255, green: Double(hex >> 8 & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

extension GeoPoint {
    var coordinate: CLLocationCoordinate2D { .init(latitude: latitude, longitude: longitude) }
}

extension Provenance {
    var title: String {
        switch self {
        case .measured: "Measured"
        case .derived: "Derived"
        case .userEntered: "User-entered"
        case .external: "Imported"
        case .simulated: "Simulated"
        }
    }
}

/// A displayable value that always knows where it came from, or why it is missing.
enum FieldValue {
    case value(String, Provenance = .measured)
    case restricted
    case unavailable(String = "Unavailable")

    init(_ s: String?, _ p: Provenance = .measured, else missing: String = "Unavailable") {
        self = s.map { .value($0, p) } ?? .unavailable(missing)
    }
}

struct FieldRow: View {
    let label: String
    let value: FieldValue
    var detail: String?

    init(_ label: String, _ value: FieldValue, detail: String? = nil) {
        self.label = label
        self.value = value
        self.detail = detail
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline, spacing: 12) {
                Text(label).foregroundStyle(Theme.secondary)
                Spacer(minLength: 8)
                switch value {
                case .value(let text, let provenance):
                    VStack(alignment: .trailing, spacing: 1) {
                        Text(text).monospacedDigit().multilineTextAlignment(.trailing).textSelection(.enabled)
                        // Measured is the norm, so only exceptions are labelled.
                        if provenance != .measured { Text(provenance.title).font(.caption2).foregroundStyle(Theme.caution) }
                    }
                case .restricted: Text("Restricted by iOS").foregroundStyle(Theme.secondary).italic()
                case .unavailable(let text): Text(text).foregroundStyle(Theme.secondary).italic().multilineTextAlignment(.trailing)
                }
            }
            .font(.subheadline)
            if let detail { Text(detail).font(.caption).foregroundStyle(Theme.secondary) }
        }
        .padding(.vertical, 7)
        .accessibilityElement(children: .combine)
    }
}

struct Panel<Content: View>: View {
    var title: String?
    @ViewBuilder var content: Content

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let title { Text(title).font(.headline).accessibilityAddTraits(.isHeader) }
            VStack(alignment: .leading, spacing: 0) { content }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(16)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline))
    }
}

struct Hairline: View {
    var body: some View { Rectangle().fill(Theme.hairline).frame(height: 1) }
}

/// Filled button with dark text and icon, since white is hard to read on the light accent colour.
struct PrimaryButtonStyle: ButtonStyle {
    @Environment(\.isEnabled) private var isEnabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .fontWeight(.semibold).foregroundStyle(.black)
            .padding(.horizontal, 14).padding(.vertical, 8)
            .background(Theme.accent, in: Capsule())
            .opacity(isEnabled ? (configuration.isPressed ? 0.7 : 1) : 0.4)
            .contentShape(Capsule())
    }
}

extension ButtonStyle where Self == PrimaryButtonStyle {
    static var primary: PrimaryButtonStyle { PrimaryButtonStyle() }
}

struct StatusDot: View {
    let color: Color
    var body: some View { Circle().fill(color).frame(width: 8, height: 8).accessibilityHidden(true) }
}

struct TechnologyTag: View {
    let technology: RadioTechnology?
    var body: some View {
        Text(technology?.generation.rawValue ?? "–")
            .font(.caption2.weight(.semibold))
            .foregroundStyle(.white)
            .padding(.horizontal, 6).padding(.vertical, 3)
            .background(Theme.color(technology?.generation).opacity(0.85), in: RoundedRectangle(cornerRadius: 4))
            .accessibilityLabel(technology?.name ?? "No radio technology reported")
    }
}

/// Standard scrolling screen of panels.
struct Screen<Content: View>: View {
    let title: String
    @ViewBuilder var content: Content

    var body: some View {
        ScrollView {
            VStack(spacing: 14) { content }.padding(16)
        }
        .background(Theme.background)
        .navigationTitle(title)
        .toolbarBackground(Theme.background, for: .navigationBar)
    }
}

struct Note: View {
    let text: String
    init(_ text: String) { self.text = text }
    var body: some View {
        Text(text).font(.footnote).foregroundStyle(Theme.secondary).fixedSize(horizontal: false, vertical: true)
    }
}

enum Fmt {
    static func metres(_ v: Double, digits: Int = 0) -> String {
        abs(v) >= 10_000 ? "\((v / 1000).formatted(.number.precision(.fractionLength(1)))) km" : "\(v.formatted(.number.precision(.fractionLength(digits)))) m"
    }
    static func speed(_ v: Double) -> String { "\(v.formatted(.number.precision(.fractionLength(1)))) m/s (\((v * 3.6).formatted(.number.precision(.fractionLength(0)))) km/h)" }
    static func degrees(_ v: Double) -> String { "\(v.formatted(.number.precision(.fractionLength(0))))°" }
    static func time(_ d: Date) -> String { d.formatted(date: .omitted, time: .standard) }
    static func duration(_ s: TimeInterval) -> String {
        Duration.seconds(max(0, s)).formatted(.units(allowed: [.hours, .minutes, .seconds], width: .narrow, maximumUnitCount: 2))
    }
}

struct ShareSheet: UIViewControllerRepresentable {
    let url: URL
    func makeUIViewController(context: Context) -> UIActivityViewController {
        let c = UIActivityViewController(activityItems: [url], applicationActivities: nil)
        c.completionWithItemsHandler = { _, _, _, _ in try? FileManager.default.removeItem(at: url) }
        return c
    }
    func updateUIViewController(_ c: UIActivityViewController, context: Context) {}
}

struct ExportedFile: Identifiable {
    let url: URL
    var id: URL { url }
}
