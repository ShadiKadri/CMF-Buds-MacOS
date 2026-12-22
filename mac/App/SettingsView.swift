import SwiftUI

/// Rarely used settings: tap controls, dual connection, fit test, device info.
struct SettingsView: View {
    @EnvironmentObject var buds: BudsModel

    var body: some View {
        TabView {
            GesturesTab().tabItem { Label("Controls", systemImage: "hand.tap") }
            connectionTab.tabItem { Label("Connection", systemImage: "laptopcomputer.and.iphone") }
            fitTab.tabItem { Label("Fit test", systemImage: "ear") }
            aboutTab.tabItem { Label("Device", systemImage: "info.circle") }
        }
        .padding()
        .frame(width: 480, height: 420)
    }

    private var connectionTab: some View {
        Form {
            Toggle("Dual connection", isOn: Binding(get: { buds.dualOn }, set: { buds.setDual($0) }))
            Text("Connect to two devices at once. The buds may restart when you change this.")
                .font(.caption).foregroundStyle(.secondary)
            Section("Paired devices") {
                if buds.dualList.isEmpty { Text("—").foregroundStyle(.secondary) }
                ForEach(buds.dualList) { d in
                    HStack {
                        VStack(alignment: .leading) {
                            Text(d.name.isEmpty ? d.id : d.name) + Text(d.isSelf ? "  (this Mac)" : "").foregroundColor(.secondary)
                            Text(d.connected ? "Connected" : "Not connected").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        if !d.isSelf { Button(d.connected ? "Disconnect" : "Connect") { buds.toggleDualDevice(d) } }
                    }
                }
            }
            Section("App") {
                Toggle("Connect automatically when the buds connect to this Mac", isOn: $buds.autoConnect)
            }
        }.formStyle(.grouped)
    }

    private var fitTab: some View {
        VStack(spacing: 16) {
            Text("Wear both buds, stay quiet, then start the test.").foregroundStyle(.secondary)
            Button("Start test") { buds.startFitTest() }.controlSize(.large)
            HStack(spacing: 30) { fitBox("Left", buds.fit?.0); fitBox("Right", buds.fit?.1) }
            Spacer()
        }.padding(.top, 30)
    }

    private func fitBox(_ side: String, _ v: UInt8?) -> some View {
        let (text, color): (String, Color) = switch v {
            case nil: ("—", .secondary)
            case 0: ("Good fit", .green)
            case 1: ("Adjust / try another tip", .orange)
            case 2: ("Not detected", .secondary)
            default: ("Unknown", .secondary)
        }
        return VStack { Text(side).foregroundStyle(.secondary); Text(text).font(.headline).foregroundStyle(color) }
            .frame(width: 170, height: 70).background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 10))
    }

    private var aboutTab: some View {
        Form {
            LabeledContent("Model", value: "CMF Buds Pro 2 (\(buds.variant))")
            LabeledContent("Firmware", value: buds.firmware.isEmpty ? "—" : buds.firmware)
            LabeledContent("Audio codec", value: buds.codec.isEmpty ? "—" : buds.codec)
            Button("Re-detect model on next connect") { buds.forgetModel() }
        }.formStyle(.grouped)
    }
}

// MARK: tap controls

private struct Opt: Hashable { let code: UInt8; let label: String }
private let noiseCodes: [UInt8: [Bool]] = [10: [true, true, true], 20: [false, true, true], 21: [true, false, true], 22: [true, true, false]]
private let NOISE: UInt8 = 0   // placeholder code meaning "Noise control"

private struct Slot: Identifiable { let btn: UInt8; let type: UInt8; let name: String; let note: String?; let opts: [Opt]
    var id: String { "\(btn)-\(type)" } }

private let budSlots: [Slot] = [
    Slot(btn: 1, type: 2, name: "Double tap", note: "Also answers calls", opts: [Opt(code: 2, label: "Play / Pause"), Opt(code: 8, label: "Skip back"), Opt(code: 9, label: "Skip forward"), Opt(code: 11, label: "Voice assistant"), Opt(code: 1, label: "No action")]),
    Slot(btn: 1, type: 3, name: "Triple tap", note: "Also hangs up / declines calls", opts: [Opt(code: 8, label: "Skip back"), Opt(code: 9, label: "Skip forward"), Opt(code: 11, label: "Voice assistant"), Opt(code: 1, label: "No action")]),
    Slot(btn: 1, type: 7, name: "Tap & hold", note: nil, opts: [Opt(code: NOISE, label: "Noise control"), Opt(code: 11, label: "Voice assistant"), Opt(code: 1, label: "No action")]),
    Slot(btn: 1, type: 9, name: "Double tap & hold", note: nil, opts: [Opt(code: 18, label: "Volume up"), Opt(code: 19, label: "Volume down"), Opt(code: 11, label: "Voice assistant"), Opt(code: 1, label: "No action")]),
]
private let caseOpts = [Opt(code: 2, label: "Play / Pause"), Opt(code: 9, label: "Skip forward"), Opt(code: 8, label: "Skip back"), Opt(code: 11, label: "Voice assistant"), Opt(code: 17, label: "Low lag mode on/off"), Opt(code: 1, label: "No action")]
private let caseSlots: [Slot] = [
    Slot(btn: 1, type: 1, name: "Single press", note: nil, opts: caseOpts),
    Slot(btn: 1, type: 2, name: "Double press", note: nil, opts: caseOpts),
    Slot(btn: 1, type: 3, name: "Triple press", note: nil, opts: caseOpts),
    Slot(btn: 1, type: 7, name: "Press & hold", note: nil, opts: [Opt(code: NOISE, label: "Noise control"), Opt(code: 11, label: "Voice assistant"), Opt(code: 17, label: "Low lag mode on/off"), Opt(code: 1, label: "No action")]),
    Slot(btn: 1, type: 10, name: "Rotate dial", note: nil, opts: [Opt(code: 23, label: "Volume control"), Opt(code: 1, label: "No action")]),
    Slot(btn: 9, type: 2, name: "Double press (calls)", note: nil, opts: [Opt(code: 3, label: "Answer calls"), Opt(code: 25, label: "Answer / mute mic in calls"), Opt(code: 1, label: "No action")]),
    Slot(btn: 9, type: 3, name: "Triple press (calls)", note: nil, opts: [Opt(code: 26, label: "Hang up / decline"), Opt(code: 1, label: "No action")]),
]

private struct GesturesTab: View {
    @EnvironmentObject var buds: BudsModel
    @State private var side: UInt8 = 2

    var body: some View {
        VStack {
            Picker("", selection: $side) { Text("Left bud").tag(UInt8(2)); Text("Right bud").tag(UInt8(3)); Text("Case dial").tag(UInt8(4)) }
                .pickerStyle(.segmented).labelsHidden()
            Form {
                ForEach(side == 4 ? caseSlots : budSlots) { slot in row(slot) }
            }.formStyle(.grouped)
        }
    }

    @ViewBuilder private func row(_ slot: Slot) -> some View {
        let act = buds.gestureAction(dev: side, btn: slot.btn, type: slot.type)
        let isNoise = act.map { noiseCodes[$0] != nil } ?? false
        let selected: UInt8? = isNoise ? NOISE : act
        VStack(alignment: .leading, spacing: 6) {
            Picker(selection: Binding<UInt8>(get: { selected ?? 255 }, set: { code in
                buds.setGesture(dev: side, btn: slot.btn, type: slot.type, act: code == NOISE ? (isNoise ? act! : 22) : code)
            })) {
                if selected == nil { Text("—").tag(UInt8(255)) }
                ForEach(slot.opts, id: \.self) { Text($0.label).tag($0.code) }
            } label: {
                VStack(alignment: .leading) {
                    Text(slot.name)
                    if let n = slot.note { Text(n).font(.caption).foregroundStyle(.secondary) }
                }
            }
            if isNoise, let a = act, let cyc = noiseCodes[a] {
                HStack(spacing: 14) {
                    Text("Cycle through:").font(.caption).foregroundStyle(.secondary)
                    ForEach(0..<3, id: \.self) { i in
                        Toggle(["Transparency", "Noise cancel", "Off"][i], isOn: Binding(get: { cyc[i] }, set: { on in
                            var v = cyc; v[i] = on
                            if let code = noiseCodes.first(where: { $0.value == v })?.key {
                                buds.setGesture(dev: side, btn: slot.btn, type: slot.type, act: code)
                            }
                        })).toggleStyle(.checkbox).font(.caption)
                    }
                }
            }
        }
    }
}
