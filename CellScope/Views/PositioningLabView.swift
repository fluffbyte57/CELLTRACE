import Charts
import MapKit
import SwiftData
import SwiftUI

struct PositioningLabView: View {
    @Environment(PositioningLabModel.self) private var lab
    @State private var camera = MapCameraPosition.automatic
    @State private var editing: PositioningLabModel.Site?
    @State private var placing = false
    @State private var picksTower = false

    var body: some View {
        @Bindable var lab = lab
        Screen(title: "Position solver") {
            VStack(spacing: 8) {
                map
                HStack {
                    if lab.isFullySimulated { Label("Simulated distances", systemImage: "wand.and.rays").foregroundStyle(Theme.caution) }
                    else if lab.sites.contains(where: { $0.provenance == .simulated && $0.distance != nil }) { Label("Mixed: some distances are simulated", systemImage: "wand.and.rays").foregroundStyle(Theme.caution) }
                    else { Text("Distances entered by you").foregroundStyle(Theme.secondary) }
                    Spacer()
                    Button(placing ? "Tap the map" : "Move receiver") { placing.toggle() }
                }
                .font(.footnote)
            }
            result
            sites
            Panel(title: "Simulator") {
                Note("Places a fictional receiver and works out what distances noisy towers would report. It never uses your GPS position or cellular data.")
                    .padding(.bottom, 8)
                HStack {
                    Text("Noise, 1σ").foregroundStyle(Theme.secondary)
                    Slider(value: $lab.noise, in: 0...500, step: 10)
                    Text(Fmt.metres(lab.noise)).monospacedDigit().frame(width: 60, alignment: .trailing)
                }
                .font(.subheadline)
                HStack {
                    Text("Timing-advance steps").foregroundStyle(Theme.secondary)
                    Spacer()
                    Picker("Timing-advance steps", selection: $lab.quantisation) {
                        ForEach(RangeSimulator.Quantisation.allCases) { Text($0.title).tag($0) }
                    }
                    .labelsHidden()
                }
                .font(.subheadline)
                HStack(spacing: 10) {
                    Button(lab.isFullySimulated ? "New random noise" : "Replace all with simulated") { lab.simulate(newNoise: true) }.buttonStyle(.borderedProminent).disabled(lab.receiver == nil || lab.sites.isEmpty)
                    Button("Reset example") { lab.loadExample(); camera = .automatic }.buttonStyle(.bordered)
                }
                .padding(.top, 10)
            }
            .onChange(of: lab.noise) { lab.resimulateIfSimulated() }
            .onChange(of: lab.quantisation) { lab.resimulateIfSimulated() }
            assumptions
        }
        .navigationBarTitleDisplayMode(.inline)
        .sheet(item: $editing) { SiteEditor(site: $0) }
        .sheet(isPresented: $picksTower) { TowerPicker { t in lab.sites.append(.init(name: t.title, position: t.position)); camera = .automatic } }
    }

    private var map: some View {
        MapReader { proxy in
            Map(position: $camera) {
                towerLayer
                estimateLayer
                receiverLayer
            }
            .mapStyle(.standard(elevation: .flat, emphasis: .muted))
            .onTapGesture { point in
                guard placing, let c = proxy.convert(point, from: .local) else { return }
                lab.receiver = GeoPoint(latitude: c.latitude, longitude: c.longitude)
                lab.resimulateIfSimulated()
                placing = false
            }
        }
        .frame(height: 340)
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(placing ? Theme.caution : Theme.hairline))
    }

    @MapContentBuilder private var towerLayer: some MapContent {
        ForEach(lab.solvedSites) { s in
            MapCircle(center: s.position.coordinate, radius: s.distance ?? 0).foregroundStyle(.clear).stroke(Theme.series, lineWidth: 1.5)
        }
        ForEach(lab.sites) { s in
            Annotation(s.name, coordinate: s.position.coordinate) { TowerGlyph() }
        }
    }

    @MapContentBuilder private var estimateLayer: some MapContent {
        if let s = lab.solution {
            MapPolygon(coordinates: TriangulationEngine.ellipsePoints(center: s.position, s.ellipse95).map(\.coordinate))
                .foregroundStyle(Theme.caution.opacity(0.2)).stroke(Theme.caution, lineWidth: 1.5)
            Annotation("Estimate", coordinate: s.position.coordinate) {
                Circle().fill(Theme.caution).frame(width: 12, height: 12).overlay(Circle().strokeBorder(.black, lineWidth: 1.5))
            }
            if let alt = s.alternative {
                Annotation("Also possible", coordinate: alt.coordinate) { Circle().strokeBorder(Theme.caution, lineWidth: 2).frame(width: 12, height: 12) }
            }
        }
    }

    @MapContentBuilder private var receiverLayer: some MapContent {
        if let r = lab.receiver {
            Annotation("Simulated receiver", coordinate: r.coordinate) { Image(systemName: "xmark").font(.caption.bold()).foregroundStyle(.white) }
        }
    }

    private var result: some View {
        Panel(title: "Estimate") {
            if let s = lab.solution {
                let tag: Provenance = lab.isFullySimulated ? .simulated : .derived
                FieldRow("Position", .value(CoordinateFormat.string(s.position, accuracy: s.ellipse95.semiMajor), tag))
                Hairline()
                FieldRow("95% region", .value("\(Fmt.metres(s.ellipse95.semiMajor)) × \(Fmt.metres(s.ellipse95.semiMinor))"),
                         detail: "Half-lengths of the ellipse, long axis at \(Fmt.degrees(s.ellipse95.bearing)) from north. Holds only if the σ values are honest.")
                Hairline()
                FieldRow("Geometry (HDOP)", .value(s.hdop.formatted(.number.precision(.fractionLength(2)))),
                         detail: s.hdop < 1.5 ? "Well-spread towers." : s.hdop < 4 ? "Usable. Towers more evenly around the receiver would help." : "Weak. Small distance errors become large position errors.")
                Hairline()
                FieldRow("Fit (reduced χ²)", .value(s.reducedChiSquare.formatted(.number.precision(.fractionLength(2)))),
                         detail: s.reducedChiSquare > 4 ? "The distances disagree by more than their stated uncertainty. The 95% region is too optimistic." : "Consistent with the stated uncertainty.")
                if let r = lab.receiver, lab.isFullySimulated {
                    Hairline()
                    FieldRow("Error from simulated truth", .value(Fmt.metres(s.position.distance(to: r)), .simulated))
                }
                if s.alternative != nil {
                    Label("Another position fits about as well, usually because the towers are nearly in line. Add one off to the side.", systemImage: "exclamationmark.triangle")
                        .font(.footnote).foregroundStyle(Theme.caution).padding(.vertical, 8)
                }
                Text("Residual per tower, metres").font(.subheadline.weight(.medium)).padding(.top, 14).padding(.bottom, 6)
                let rows = Array(zip(lab.solvedSites, s.residuals))
                Chart(rows, id: \.0.id) { site, residual in
                    BarMark(x: .value("Residual", residual), y: .value("Tower", site.name), height: .fixed(12))
                        .foregroundStyle(Theme.series).cornerRadius(3)
                        .annotation(position: residual < 0 ? .leading : .trailing) {
                            Text(residual.formatted(.number.precision(.fractionLength(0)).sign(strategy: .always(includingZero: false)))).font(.caption2).monospacedDigit().foregroundStyle(Theme.secondary)
                        }
                }
                .chartXScale(domain: -residualLimit(s)...residualLimit(s))
                .chartXAxis { AxisMarks { _ in AxisGridLine().foregroundStyle(Theme.hairline); AxisValueLabel() } }
                .frame(height: CGFloat(rows.count) * 28 + 28)
                Note("Positive means the estimate is farther from the tower than the distance supplied.").padding(.top, 6)
            } else if let f = lab.failure { Note(f) }
        }
    }

    /// Leaves room for the value labels either side of zero.
    private func residualLimit(_ s: TriangulationEngine.Solution) -> Double { max(1, (s.residuals.map(abs).max() ?? 1) * 1.4) }

    private var sites: some View {
        Panel(title: "Towers") {
            ForEach(lab.sites) { s in
                HStack {
                    Button { editing = s } label: {
                        VStack(alignment: .leading, spacing: 2) {
                            Text(s.name).font(.subheadline.weight(.medium)).foregroundStyle(.white)
                            Text(s.distance.map { "\(Fmt.metres($0)) ± \(Fmt.metres(s.sigma)), \(s.provenance.title.lowercased())" } ?? "No distance yet. Not used.")
                                .font(.caption).monospacedDigit().foregroundStyle(Theme.secondary)
                        }
                        .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                    }
                    .buttonStyle(.plain)
                    .accessibilityHint("Edits this tower")
                    Button { lab.sites.removeAll { $0.id == s.id } } label: { Image(systemName: "minus.circle") }.accessibilityLabel("Remove \(s.name)")
                }
                .padding(.vertical, 8)
                Hairline()
            }
            HStack(spacing: 10) {
                Button("Add tower") {
                    let base = lab.sites.last?.position ?? lab.receiver ?? GeoPoint(latitude: 0, longitude: 0)
                    editing = .init(name: "Tower \(lab.sites.count + 1)", position: base)
                }
                Button("From library") { picksTower = true }
            }
            .buttonStyle(.bordered).padding(.top, 10)
        }
    }

    private var assumptions: some View {
        Panel(title: "The maths and its assumptions") {
            Text("minimise  Σ ((‖p − aᵢ‖ − dᵢ) / σᵢ)²").font(.callout.monospaced()).padding(.bottom, 8)
            VStack(alignment: .leading, spacing: 8) {
                Text("p is the unknown position, aᵢ each tower, dᵢ its distance and σᵢ how uncertain that distance is. More certain distances count for more.")
                Text("The fit uses Levenberg–Marquardt from several starting points, so it can detect a second position that fits equally well.")
                Text("Uncertainty is the inverse of JᵀWJ, scaled to 95% for two dimensions (χ² = 5.99).")
                Text("Assumed: towers and receiver at the same height, a locally flat Earth, exact tower positions, and independent errors that average to zero.")
                Text("Reality is harsher. Reflections make measured paths longer, never shorter, so real errors do not average out and real regions are larger than shown.")
            }
            .font(.footnote).foregroundStyle(Theme.secondary)
        }
    }
}

private struct SiteEditor: View {
    @Environment(PositioningLabModel.self) private var lab
    @Environment(\.dismiss) private var dismiss
    @State var site: PositioningLabModel.Site

    var body: some View {
        NavigationStack {
            Form {
                Section("Tower") {
                    TextField("Name", text: $site.name)
                    LabeledContent("Latitude") { number($site.position.latitude) }
                    LabeledContent("Longitude") { number($site.position.longitude) }
                }
                Section {
                    LabeledContent("Distance, m") {
                        TextField("Required", value: $site.distance, format: .number.grouping(.never)).keyboardType(.decimalPad).multilineTextAlignment(.trailing)
                    }
                    LabeledContent("Uncertainty 1σ, m") { number($site.sigma) }
                } header: { Text("Distance estimate") } footer: {
                    Text("Supply this yourself. CellScope never derives a distance from GPS, radio technology or link quality.")
                }
            }
            .navigationTitle("Edit tower").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") {
                        var next = site
                        if let i = lab.sites.firstIndex(where: { $0.id == site.id }) {
                            // Moving a tower or retyping its distance means the value is no longer the simulator's.
                            let old = lab.sites[i]
                            if old.distance != next.distance || old.position != next.position || old.sigma != next.sigma { next.provenance = .userEntered }
                            lab.sites[i] = next
                        } else { lab.sites.append(next) }
                        dismiss()
                    }
                    .disabled(!site.position.isValid || site.sigma <= 0 || (site.distance ?? 0) < 0 || site.name.isEmpty)
                }
            }
        }
    }

    private func number(_ v: Binding<Double>) -> some View {
        TextField("", value: v, format: .number.grouping(.never).precision(.fractionLength(0...7))).keyboardType(.numbersAndPunctuation).multilineTextAlignment(.trailing)
    }
}

private struct TowerPicker: View {
    let pick: (ReferenceTower) -> Void
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \ReferenceTower.addedAt, order: .reverse) private var towers: [ReferenceTower]
    @State private var search = ""

    private var results: [ReferenceTower] {
        let matches = towers.lazy.filter { search.isEmpty || $0.title.localizedCaseInsensitiveContains(search) || $0.summary.localizedCaseInsensitiveContains(search) }
        return Array(matches.prefix(200))
    }

    var body: some View {
        NavigationStack {
            List(results) { t in
                Button { pick(t); dismiss() } label: {
                    VStack(alignment: .leading) { Text(t.title).foregroundStyle(.white); Note(t.summary) }
                }
            }
            .overlay { if towers.isEmpty { ContentUnavailableView("No towers", systemImage: "antenna.radiowaves.left.and.right", description: Text("Import a dataset or add towers in Tower library first.")) } }
            .searchable(text: $search)
            .navigationTitle("Tower library").navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } } }
        }
    }
}
