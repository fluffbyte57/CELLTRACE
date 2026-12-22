import SwiftUI

struct PositioningGuideView: View {
    fileprivate enum Method: CaseIterable, Identifiable {
        case trilateration, triangulation, gps, sector, network
        var id: Self { self }

        var title: String {
            switch self {
            case .trilateration: "Trilateration"
            case .triangulation: "Triangulation"
            case .gps: "GPS positioning"
            case .sector: "Cell-sector positioning"
            case .network: "Network-based location"
            }
        }

        var measures: String {
            switch self {
            case .trilateration: "Distances"
            case .triangulation: "Angles"
            case .gps: "Satellite signal timing"
            case .sector: "Which sector serves the phone"
            case .network: "Timing and angles, measured by or for the carrier"
            }
        }

        var text: String {
            switch self {
            case .trilateration: "Each known distance puts you on a circle around that tower. Two circles usually cross twice; a third picks the right crossing. Real distances contain error, so the circles rarely meet at a point and a least-squares fit finds the best compromise. This is what the position solver does."
            case .triangulation: "Each known angle puts you on a line from that tower. Two lines cross once. Errors grow with distance, because one degree is about 17 metres sideways per kilometre. People often say “cell tower triangulation” when they mean trilateration, or just sector location."
            case .gps: "The receiver times signals from at least four satellites to solve for three position coordinates and its own clock error. It is trilateration with an unknown clock, done inside your phone. It is typically good to a few metres in the open and says nothing about cell towers. iOS may also blend in Wi-Fi and cell data."
            case .sector: "A site is commonly split into sectors about 120° wide. Knowing the serving sector places a phone somewhere in a wedge. Adding timing advance narrows it to an arc: steps are about 78 m in LTE and 554 m in GSM. In rural areas the wedge can be many kilometres long."
            case .network: "The carrier combines uplink timing (UTDOA), downlink time differences reported by the phone (OTDOA in LTE, DL-TDOA in 5G), round-trip times and beam angles. It knows its antenna positions and has synchronised clocks. Apps have access to none of these measurements."
            }
        }

        var accuracy: String {
            switch self {
            case .trilateration, .triangulation: "Depends on measurement error and geometry"
            case .gps: "About 3 to 10 m outdoors"
            case .sector: "Hundreds of metres to many kilometres"
            case .network: "Tens to hundreds of metres; better with 5G"
            }
        }
    }

    var body: some View {
        Screen(title: "Positioning methods") {
            ForEach(Method.allCases) { m in
                Panel(title: m.title) {
                    MethodDiagram(method: m).frame(height: 150).padding(.bottom, 10).accessibilityHidden(true)
                    Text(m.text).font(.subheadline).fixedSize(horizontal: false, vertical: true).padding(.bottom, 8)
                    Hairline()
                    FieldRow("Measures", .value(m.measures))
                    Hairline()
                    FieldRow("Typical accuracy", .value(m.accuracy))
                }
            }
            Note("Accuracy figures are typical orders of magnitude. Diagrams are illustrative, not data.")
        }
        .navigationBarTitleDisplayMode(.inline)
    }
}

private struct MethodDiagram: View {
    let method: PositioningGuideView.Method

    var body: some View {
        Canvas { ctx, size in
            let phone = CGPoint(x: size.width * 0.5, y: size.height * 0.52)
            let sites = [CGPoint(x: size.width * 0.24, y: size.height * 0.3), CGPoint(x: size.width * 0.78, y: size.height * 0.24), CGPoint(x: size.width * 0.6, y: size.height * 0.9)]
            let line = StrokeStyle(lineWidth: 1.5), dash = StrokeStyle(lineWidth: 1, dash: [4, 4])

            func segment(_ a: CGPoint, _ b: CGPoint, _ color: Color, _ style: StrokeStyle) {
                ctx.stroke(Path { $0.move(to: a); $0.addLine(to: b) }, with: .color(color), style: style)
            }
            func circle(_ c: CGPoint, _ r: CGFloat) -> Path { Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: 2 * r, height: 2 * r)) }
            func distance(_ a: CGPoint, _ b: CGPoint) -> CGFloat { hypot(a.x - b.x, a.y - b.y) }

            switch method {
            case .trilateration:
                for s in sites {
                    ctx.stroke(circle(s, distance(s, phone)), with: .color(Theme.series), style: line)
                    segment(s, phone, Theme.secondary, dash)
                }
            case .triangulation:
                for s in sites.prefix(2) {
                    let end = CGPoint(x: s.x + (phone.x - s.x) * 1.7, y: s.y + (phone.y - s.y) * 1.7)
                    segment(s, end, Theme.series, line)
                    segment(s, CGPoint(x: s.x, y: s.y - 24), Theme.secondary, dash)
                    let angle = Angle(radians: atan2(phone.y - s.y, phone.x - s.x))
                    ctx.stroke(Path { $0.addArc(center: s, radius: 16, startAngle: .degrees(-90), endAngle: angle, clockwise: angle.degrees > 90) }, with: .color(Theme.caution), style: line)
                }
            case .gps:
                for x in [0.12, 0.36, 0.64, 0.88] {
                    let sat = CGPoint(x: size.width * x, y: size.height * (0.12 + abs(x - 0.5) * 0.25))
                    segment(sat, phone, Theme.series, dash)
                    ctx.draw(Text(Image(systemName: "dot.radiowaves.up.forward")).foregroundStyle(.white), at: sat)
                }
            case .sector:
                let s = CGPoint(x: size.width * 0.2, y: size.height * 0.55)
                let r = distance(s, phone)
                func wedge(_ inner: CGFloat, _ outer: CGFloat) -> Path {
                    Path {
                        $0.addArc(center: s, radius: outer, startAngle: .degrees(-50), endAngle: .degrees(50), clockwise: false)
                        if inner > 0 { $0.addArc(center: s, radius: inner, startAngle: .degrees(50), endAngle: .degrees(-50), clockwise: true) } else { $0.addLine(to: s) }
                        $0.closeSubpath()
                    }
                }
                ctx.clip(to: Path(CGRect(origin: .zero, size: size)))
                ctx.fill(wedge(0, r * 1.7), with: .color(Theme.series.opacity(0.2)))
                ctx.fill(wedge(r - 12, r + 12), with: .color(Theme.series.opacity(0.6)))
            case .network:
                let core = CGPoint(x: size.width * 0.93, y: size.height * 0.62)
                for s in sites {
                    segment(phone, s, Theme.series, line)
                    segment(s, core, Theme.secondary, dash)
                }
                ctx.draw(Text(Image(systemName: "server.rack")).foregroundStyle(.white), at: core)
            }

            let towers: [CGPoint] = switch method {
            case .gps: []
            case .sector: [CGPoint(x: size.width * 0.2, y: size.height * 0.55)]
            case .triangulation: Array(sites.prefix(2))
            default: sites
            }
            for t in towers {
                ctx.fill(Path(roundedRect: CGRect(x: t.x - 6, y: t.y - 6, width: 12, height: 12), cornerRadius: 2), with: .color(.white))
            }
            ctx.fill(circle(phone, 9), with: .color(Theme.panel))
            ctx.fill(circle(phone, 6), with: .color(Theme.caution))
        }
        .clipped()
    }
}
