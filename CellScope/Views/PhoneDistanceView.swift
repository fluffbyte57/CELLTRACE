import SwiftUI

struct PhoneDistanceView: View {
    @State private var ranger = PhoneRanger()
    @Environment(\.scenePhase) private var scene

    var body: some View {
        Screen(title: "iPhone distance") {
            if !PhoneRanger.isSupported {
                Panel(title: "Not available") { Note("This needs the Ultra Wideband chip in iPhone 11 and later. The SE and “e” models do not have it.") }
            } else if ranger.phase == .measuring {
                measuring
            } else {
                Panel(title: "This is \(ranger.name)") {
                    Note("Open this screen on the other iPhone too, then tap its name on one of them. Both need Wi-Fi and Bluetooth on.")
                }
                if let m = ranger.message { Text(m).font(.footnote).foregroundStyle(Theme.caution).frame(maxWidth: .infinity, alignment: .leading) }
                if ranger.phase == .waiting {
                    Panel {
                        HStack(spacing: 10) {
                            ProgressView()
                            Text("Connecting to \(ranger.partner ?? "the other iPhone")").font(.subheadline)
                            Spacer()
                            Button("Cancel") { ranger.disconnect() }
                        }
                    }
                } else {
                    Panel(title: "Nearby iPhones") {
                        if ranger.peers.isEmpty { HStack(spacing: 10) { ProgressView(); Note("Looking for an iPhone with this screen open.") } }
                        ForEach(ranger.peers, id: \.self) { p in
                            Button { ranger.connect(to: p) } label: {
                                HStack { Text(p.displayName); Spacer(); Text("Connect").foregroundStyle(Theme.accent) }
                                    .font(.subheadline).frame(minHeight: 44).contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                        }
                    }
                }
            }
            Panel(title: "How it works") {
                Text("The phones exchange Ultra Wideband pulses and time them, so this measures distance instead of guessing it from signal strength. Walls, bodies and metal can still block or delay the pulses.").font(.subheadline)
                Note("The phones talk directly to each other. Nothing is saved or sent anywhere else. This is a different technology from Verizon's 5G Ultra Wideband.").padding(.top, 8)
            }
        }
        .navigationBarTitleDisplayMode(.inline)
        .onAppear { ranger.start() }
        .onDisappear { ranger.stop() }
        .onChange(of: scene) { _, new in if new == .background { ranger.stop() } else if new == .active { ranger.start() } }
        .alert("Measure distance with \(ranger.request ?? "")?", isPresented: Binding(get: { ranger.request != nil }, set: { _ in /* only the buttons answer */ })) {
            Button("Accept") { ranger.respond(accept: true) }
            Button("Decline", role: .cancel) { ranger.respond(accept: false) }
        } message: { Text("While connected, both phones see how far apart they are.") }
    }

    private var measuring: some View {
        Panel(title: "Distance to \(ranger.partner ?? "the other iPhone")") {
            // Redraws every second so a reading that has stopped updating is marked as old.
            TimelineView(.periodic(from: .now, by: 1)) { t in
                if let r = ranger.reading {
                    let age = t.date.timeIntervalSince(r.time)
                    VStack(alignment: .leading, spacing: 6) {
                        Text("\(r.distance.formatted(.number.precision(.fractionLength(r.distance < 10 ? 2 : 1)))) m")
                            .font(.system(size: 56, weight: .semibold, design: .rounded)).monospacedDigit().contentTransition(.numericText())
                            .opacity(age > 3 ? 0.4 : 1)
                        if age > 3 { Text("Last measured \(Fmt.duration(age)) ago").font(.footnote).foregroundStyle(Theme.caution) }
                        if let b = r.bearing, age <= 3 {
                            HStack(spacing: 8) {
                                Image(systemName: "location.north.fill").rotationEffect(.degrees(b)).foregroundStyle(Theme.accent)
                                Text(abs(b) < 8 ? "Straight ahead" : "\(Fmt.degrees(abs(b))) to the \(b > 0 ? "right" : "left")").monospacedDigit()
                            }
                            .font(.subheadline)
                        } else { Note("No direction right now. Some iPhones never give one to this kind of measurement.") }
                    }
                } else {
                    HStack(spacing: 10) { ProgressView(); Note("Waiting for a measurement. Move closer, with a clear view between the phones and both screens on.") }
                }
            }
            Button("Disconnect") { ranger.disconnect() }.buttonStyle(.primary).padding(.top, 14)
        }
    }
}
