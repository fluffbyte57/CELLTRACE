import SwiftUI

struct FindDeviceView: View {
    let device: BluetoothRanger.Device
    let surroundings: BluetoothDistance.Surroundings
    @State private var finder = DirectionFinder()
    @Environment(\.scenePhase) private var scene

    private var isAhead: Bool { finder.estimate.map { $0.quality == .good && abs($0.bearing) < 0.2 } ?? false }

    var body: some View {
        Screen(title: device.name ?? "Unnamed device") {
            switch finder.phase {
            case .unsupported: Note("Direction needs ARKit motion tracking, which is not available here.")
            case .cameraDenied: Note("Direction needs the camera to track how the phone moves. No picture is kept. Allow Camera in Settings > Apps > CellScope.")
            case .starting: ProgressView().padding(60)
            case .running: running
            }
            Panel(title: "Experimental") {
                Text("Bluetooth gives apps no direction. CellScope works it out from how the signal changes as you turn and walk, using the camera only to track movement.").font(.subheadline)
                Note("It works best within about 10 metres of something that stays still. Reflections can point it the wrong way, so walk a little and see whether the arrow settles.").padding(.top, 8)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .sensoryFeedback(.impact, trigger: isAhead) { _, new in new }
        .onAppear { finder.start(device, surroundings: surroundings) }
        .onDisappear { finder.stop() }
        .onChange(of: scene) { _, new in
            if new == .background { finder.stop() } else if new == .active { finder.start(device, surroundings: surroundings) }
        }
    }

    @ViewBuilder private var running: some View {
        let e = finder.estimate, quality = e?.quality ?? .searching
        VStack(spacing: 14) {
            ZStack {
                Circle().strokeBorder(Theme.hairline, lineWidth: 2)
                Circle().trim(from: 0, to: finder.turnCoverage).stroke(Theme.accent.opacity(0.5), style: StrokeStyle(lineWidth: 4, lineCap: .round)).rotationEffect(.degrees(-90)).padding(2)
                if quality == .searching {
                    Image(systemName: "dot.radiowaves.left.and.right").font(.system(size: 60)).foregroundStyle(Theme.secondary)
                } else {
                    Image(systemName: "arrow.up").font(.system(size: 130, weight: .bold))
                        .foregroundStyle(isAhead ? Theme.good : Theme.accent).opacity(quality == .good ? 1 : 0.45)
                        .rotationEffect(.degrees(finder.arrow)).animation(.easeOut(duration: 0.25), value: finder.arrow)
                }
            }
            .frame(width: 250, height: 250)
            .accessibilityHidden(true)
            if let e, quality != .searching {
                VStack(spacing: 4) {
                    Text(e.far > 17 ? "More than \(Fmt.rough(max(1, e.near)))" : "About \(Fmt.rough(max(0.5, e.distance)))").font(.largeTitle.weight(.semibold)).monospacedDigit()
                    Text(words(e.bearing)).font(.title3)
                    Text(quality == .good ? "Estimated" : "Rough guess, keep moving").font(.caption).foregroundStyle(Theme.caution)
                }
                .accessibilityElement(children: .combine)
            }
            Text(guidance).font(.subheadline).multilineTextAlignment(.center).foregroundStyle(Theme.secondary).frame(minHeight: 44)
            if let r = finder.rssi { Note("\(Int(r)) dBm").monospacedDigit() }
        }
        .padding(.vertical, 10)
    }

    private var guidance: String {
        if !finder.isTracking { return "Hold the phone upright and move it slowly. It needs to see a lit, detailed area." }
        if !finder.isHearing { return "No signal from this device right now. It may be asleep, connected to something else, or out of range." }
        if finder.turnCoverage < 0.75 { return "Turn slowly all the way round, with the phone held close to your chest." }
        if finder.walked < 2.5 { return "Now walk a few steps." }
        if finder.sideways < 0.4 { return "Turn a corner and walk a few more steps." }
        return "Follow the arrow. It improves as you move."
    }

    private func words(_ bearing: Double) -> String {
        let d = bearing * 180 / .pi
        switch abs(d) {
        case ..<20: return "Straight ahead"
        case ..<70: return d > 0 ? "Ahead, to your right" : "Ahead, to your left"
        case ..<110: return d > 0 ? "To your right" : "To your left"
        case ..<160: return d > 0 ? "Behind, to your right" : "Behind, to your left"
        default: return "Behind you"
        }
    }
}
