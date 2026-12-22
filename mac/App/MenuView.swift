import SwiftUI

struct MenuView: View {
    @EnvironmentObject var buds: BudsModel
    @Environment(\.openWindow) private var openWindow

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            header
            switch buds.state {
            case .connected: controls
            case .connecting(let msg):
                HStack { ProgressView().controlSize(.small); Text(msg).foregroundStyle(.secondary) }
                    .frame(maxWidth: .infinity, minHeight: 60)
            case .disconnected, .failed:
                disconnectedView
            }
            Divider()
            footer
        }
        .padding(14)
        .frame(width: 330)
    }

    private var header: some View {
        HStack {
            Image(systemName: "earbuds").font(.title2)
            VStack(alignment: .leading, spacing: 1) {
                Text("CMF Buds Pro 2").font(.headline)
                Text(statusText).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            if buds.state == .connected {
                Button("Disconnect") { buds.disconnect() }.controlSize(.small)
            }
        }
    }

    private var statusText: String {
        switch buds.state {
        case .connected: return buds.syncing ? "Updating…" : "Connected"
        case .connecting: return "Connecting…"
        case .disconnected: return "Not connected"
        case .failed: return "Couldn't connect"
        }
    }

    private var disconnectedView: some View {
        VStack(alignment: .leading, spacing: 10) {
            if case .failed(let msg) = buds.state {
                Text(msg).font(.callout).foregroundStyle(.red).fixedSize(horizontal: false, vertical: true)
            }
            Button { Task { await buds.connect() } } label: {
                Text("Connect").frame(maxWidth: .infinity)
            }.buttonStyle(.borderedProminent).controlSize(.large)
            Text("Pair the buds in System Settings → Bluetooth first. Only one app or browser tab can control the buds at a time.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
    }

    private var controls: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                Text("BATTERY").font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
                Spacer()
                Button { buds.refreshBattery() } label: {
                    HStack(spacing: 4) {
                        Image(systemName: "arrow.clockwise")
                            .rotationEffect(.degrees(buds.refreshingBattery ? 360 : 0))
                            .animation(buds.refreshingBattery ? .linear(duration: 0.8).repeatForever(autoreverses: false) : .default,
                                       value: buds.refreshingBattery)
                        Text(buds.refreshingBattery ? "Refreshing…" : "Refresh")
                    }.font(.caption)
                }
                .buttonStyle(.borderless)
                .disabled(buds.refreshingBattery)
                .help("Read battery levels from the buds now")
            }
            .padding(.bottom, -8)
            HStack(spacing: 8) {
                BatteryTile(label: "Left", battery: buds.left)
                BatteryTile(label: "Right", battery: buds.right)
                BatteryTile(label: "Case", battery: buds.caseBattery, stale: !buds.caseLive,
                            note: buds.caseLive ? nil : buds.caseSeen.map { "Last seen " + $0.formatted(.relative(presentation: .named)) }
                                ?? "Put the buds in the case to read")
            }
            .opacity(buds.syncing && buds.left == nil ? 0.4 : 1)

            section("Noise control") {
                Picker("", selection: Binding(get: { buds.ancMode ?? .off }, set: { buds.setANC($0) })) {
                    Text("Noise cancel").tag(ANCMode.nc)
                    Text("Transparency").tag(ANCMode.transparency)
                    Text("Off").tag(ANCMode.off)
                }.pickerStyle(.segmented).labelsHidden()
                if buds.ancMode == .nc {
                    Picker("", selection: Binding(get: { buds.ancLevel }, set: { buds.setANC(.nc, level: $0) })) {
                        Text("High").tag(UInt8(1)); Text("Mid").tag(UInt8(2))
                        Text("Low").tag(UInt8(3)); Text("Adaptive").tag(UInt8(4))
                    }.pickerStyle(.segmented).labelsHidden().controlSize(.small)
                }
            }

            section("Equalizer") {
                Picker("", selection: Binding(get: { buds.eq ?? .dirac }, set: { buds.setEQ($0) })) {
                    ForEach(EQPreset.ordered) { Text($0.name).tag($0) }
                }.labelsHidden()
                if buds.eq == .custom {
                    HStack(spacing: 10) {
                        ForEach(0..<3, id: \.self) { i in
                            VStack(spacing: 2) {
                                Text(["Bass", "Mid", "Treble"][i]).font(.caption2).foregroundStyle(.secondary)
                                Slider(value: Binding(get: { Double(buds.custom[i]) }, set: { buds.custom[i] = Int($0.rounded()) }),
                                       in: -6...6, step: 1) { editing in if !editing { buds.sendCustomEQ() } }
                                Text("\(buds.custom[i] > 0 ? "+" : "")\(buds.custom[i]) dB").font(.caption.monospacedDigit())
                            }
                        }
                    }
                }
            }

            section("Sound") {
                Toggle("Ultra Bass", isOn: Binding(get: { buds.bassOn }, set: { buds.bassOn = $0; buds.sendBass() }))
                if buds.bassOn {
                    HStack {
                        Text("Level \(buds.bassLevel)").font(.caption.monospacedDigit()).frame(width: 52, alignment: .leading)
                        Slider(value: Binding(get: { Double(buds.bassLevel) }, set: { buds.bassLevel = Int($0.rounded()) }),
                               in: Double(buds.bassRange.lowerBound)...Double(buds.bassRange.upperBound), step: 1) { editing in
                            if !editing { buds.sendBass() }
                        }
                    }
                }
                Toggle("Spatial audio", isOn: Binding(get: { buds.spatial }, set: { buds.setSpatial($0) }))
                Toggle("In-ear detection", isOn: Binding(get: { buds.inEar }, set: { buds.setInEar($0) }))
                Toggle("Low lag mode", isOn: Binding(get: { buds.lowLag }, set: { buds.setLowLag($0) }))
            }
            .toggleStyle(.switch).controlSize(.small)

            section("Find my buds") {
                HStack {
                    Button(buds.ringing.contains(2) ? "Stop left" : "Ring left") { buds.ring(2) }
                    Button(buds.ringing.contains(3) ? "Stop right" : "Ring right") { buds.ring(3) }
                }
            }
        }
        .onAppear { buds.refreshBattery() }   // fresh numbers every time the popover opens
    }

    private var footer: some View {
        HStack {
            Button("More settings…") {
                openWindow(id: "settings")
                NSApp.activate(ignoringOtherApps: true)
            }
            Spacer()
            Button("Quit") { buds.disconnect(); NSApp.terminate(nil) }
        }
        .buttonStyle(.borderless).font(.callout)
    }

    @ViewBuilder
    private func section<C: View>(_ title: String, @ViewBuilder _ content: () -> C) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(title.uppercased()).font(.caption2.weight(.semibold)).foregroundStyle(.secondary)
            content()
        }
    }
}

struct BatteryTile: View {
    let label: String
    let battery: Battery?
    var stale = false
    var note: String? = nil
    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption).foregroundStyle(.secondary)
            HStack(spacing: 3) {
                Text(battery.map { "\($0.level)%" } ?? "—").font(.title3.weight(.semibold).monospacedDigit())
                if battery?.charging == true && !stale { Image(systemName: "bolt.fill").font(.caption).foregroundStyle(.yellow) }
            }
            .opacity(stale ? 0.5 : 1)
            ProgressView(value: Double(battery?.level ?? 0), total: 100)
                .tint((battery?.level ?? 100) <= 15 ? .red : .green)
                .opacity(stale ? 0.5 : 1)
            if let note {
                Text(note).font(.system(size: 9)).foregroundStyle(.secondary).lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(8)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 8))
    }
}
