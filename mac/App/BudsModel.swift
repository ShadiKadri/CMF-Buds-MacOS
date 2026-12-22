import Foundation
import IOBluetooth
import SwiftUI
import os

let log = Logger(subsystem: "com.budsdeck.mac", category: "buds")

enum ANCMode: String, CaseIterable, Identifiable { case nc, transparency, off; var id: String { rawValue } }

struct Battery: Equatable { var level: Int; var charging: Bool }

struct GestureRecord: Equatable { var dev: UInt8; var btn: UInt8; var type: UInt8; var act: UInt8 }

struct DualDevice: Identifiable, Equatable { var mac: [UInt8]; var name: String; var isSelf: Bool; var connected: Bool
    var id: String { hexString(mac) } }

enum EQPreset: Int, CaseIterable, Identifiable {
    case dirac = 0, rock = 1, electronic = 2, pop = 3, vocals = 4, classical = 5, custom = 6
    var id: Int { rawValue }
    static let ordered: [EQPreset] = [.dirac, .pop, .rock, .classical, .electronic, .vocals, .custom]
    var name: String {
        switch self { case .dirac: "Dirac Opteo"; case .pop: "Pop"; case .rock: "Rock"; case .classical: "Classical"
        case .electronic: "Electronic"; case .vocals: "Enhance vocals"; case .custom: "Custom" }
    }
}

@MainActor
final class BudsModel: ObservableObject {
    enum State: Equatable { case disconnected, connecting(String), connected, failed(String) }

    @Published var state: State = .disconnected { didSet { log.info("state \(String(describing: self.state), privacy: .public)") } }
    @Published var syncing = false
    @Published var left: Battery?
    @Published var right: Battery?
    @Published var caseBattery: Battery?
    @Published var caseLive = false      // false = last known value, not reported right now
    @Published var caseSeen: Date?
    @Published var refreshingBattery = false
    @Published var ancMode: ANCMode?
    @Published var ancLevel: UInt8 = 1          // 1 high, 2 mid, 3 low, 4 adaptive
    @Published var eq: EQPreset?
    @Published var custom: [Int] = [0, 0, 0]    // bass, mid, treble
    @Published var bassOn = false
    @Published var bassLevel = 1
    @Published var spatial = false
    @Published var inEar = false
    @Published var lowLag = false
    @Published var dualOn = false
    @Published var dualList: [DualDevice] = []
    @Published var gestures: [GestureRecord] = []
    @Published var firmware = ""
    @Published var codec = ""
    @Published var fit: (UInt8, UInt8)? = nil
    @Published var ringing: Set<UInt8> = []
    @Published var autoConnect = UserDefaults.standard.object(forKey: "autoConnect") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoConnect, forKey: "autoConnect") }
    }

    /// B172 / B187 = original, B195 = 2025 batch (3-step bass).
    var variant: String { UserDefaults.standard.string(forKey: "variant") ?? "B172" }
    var threeStageBass: Bool { variant == "B195" }
    var bassRange: ClosedRange<Int> { threeStageBass ? 0...2 : 1...5 }

    private var transport: RFCOMMTransport?
    private let reassembler = Reassembler()
    private var op: UInt8 = 0
    private var setQueue: [(cmd: UInt16, op: UInt8, frame: [UInt8])] = []
    private var inflight: (cmd: UInt16, op: UInt8, timer: Task<Void, Never>)?
    private var pending: [UInt16: (payload: [UInt8], tries: Int, task: Task<Void, Never>)] = [:]
    private var startupSent = false
    private var batteryTimer: Timer?
    private var connectNote: IOBluetoothUserNotification?
    var onChange: (() -> Void)?

    init() {
        loadLastCase()
        // Reconnect automatically whenever the buds connect to the Mac.
        connectNote = IOBluetoothDevice.register(forConnectNotifications: self, selector: #selector(deviceConnected(_:device:)))
        // Connect on launch if the buds are already connected to the Mac.
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 1_000_000_000)
            if self.autoConnect, self.transport == nil,
               RFCOMMTransport.candidates().contains(where: { $0.isConnected() }) { await self.connect() }
        }
    }

    @objc nonisolated func deviceConnected(_ note: IOBluetoothUserNotification, device: IOBluetoothDevice) {
        Task { @MainActor in
            guard self.autoConnect, self.transport == nil,
                  RFCOMMTransport.candidates().contains(where: { $0.addressString == device.addressString }) else { return }
            try? await Task.sleep(nanoseconds: 2_500_000_000)   // let the audio link settle first
            if self.transport == nil { await self.connect() }
        }
    }

    // MARK: connection

    func connect() async {
        if case .connecting = state { return }
        guard let dev = RFCOMMTransport.candidates().first(where: { $0.isConnected() }) ?? RFCOMMTransport.candidates().first else {
            state = .failed(TransportError.noBuds.localizedDescription); return
        }
        if !dev.isConnected() {
            state = .connecting("Connecting to \(dev.name ?? "buds")…")
            _ = dev.openConnection()
        }
        do {
            if UserDefaults.standard.string(forKey: "variant") == nil {
                state = .connecting("Identifying model…")
                await detectVariant(dev)
                try? await Task.sleep(nanoseconds: 1_200_000_000)   // let macOS release that channel
            }
            state = .connecting("Opening control channel…")
            let t = RFCOMMTransport(device: dev)
            t.onData = { [weak self] bytes in self?.received(bytes) }
            t.onClose = { [weak self] in self?.closed() }
            try await t.open(service: BudsUUID.spp)
            transport = t
            state = .connected
            await startup()
        } catch {
            transport = nil
            state = .failed(error.localizedDescription)
        }
    }

    func disconnect() {
        transport?.close()
        closed()
    }

    private func closed() {
        transport = nil
        batteryTimer?.invalidate(); batteryTimer = nil
        inflight?.timer.cancel(); inflight = nil; setQueue = []
        pending.values.forEach { $0.task.cancel() }; pending = [:]
        syncing = false
        ringing = []
        if state == .connected { state = .disconnected }
        onChange?()
    }

    /// The Fast Pair channel sends a 7-byte frame carrying the model id.
    private func detectVariant(_ dev: IOBluetoothDevice) async {
        let fp = RFCOMMTransport(device: dev)
        var id: String?
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            var done = false
            let finish = { if !done { done = true; c.resume() } }
            fp.onData = { b in if b.count == 7 { id = hexString(Array(b[4..<7])).uppercased(); finish() } }
            Task { @MainActor in
                do { try await fp.open(service: BudsUUID.fastPair, attempts: 2) } catch { finish(); return }
                try? await Task.sleep(nanoseconds: 3_000_000_000); finish()
            }
        }
        fp.close()
        let b195: Set<String> = ["F51D3D", "A544CE", "9EAC04", "1D07D4", "53BFE6", "072714"]
        if let id { UserDefaults.standard.set(b195.contains(id) ? "B195" : "B172", forKey: "variant") }
    }

    private func startup() async {
        syncing = true
        startupSent = false
        let steps = [Cmd.battery, Cmd.anc, Cmd.eqMode, Cmd.bass, Cmd.inEar, Cmd.latency, Cmd.spatial,
                     Cmd.gestures, Cmd.firmware, Cmd.dualOn, Cmd.codec]
        for c in steps {
            guard transport != nil else { return }
            read(c)
            try? await Task.sleep(nanoseconds: 60_000_000)
        }
        read(Cmd.dualList, [0])
        let t = UInt32(Date().timeIntervalSince1970)
        send(Cmd.setTime, [UInt8(t >> 24 & 255), UInt8(t >> 16 & 255), UInt8(t >> 8 & 255), UInt8(t & 255)])
        startupSent = true
        checkSynced()
        Task { try? await Task.sleep(nanoseconds: 8_000_000_000); self.syncing = false }
        batteryTimer?.invalidate()
        batteryTimer = Timer.scheduledTimer(withTimeInterval: 30, repeats: true) { [weak self] _ in
            Task { @MainActor in self?.read(Cmd.battery) }
        }
    }

    // MARK: sending

    func send(_ cmd: UInt16, _ payload: [UInt8] = []) {
        guard let t = transport else { return }
        op = op >= 255 ? 1 : op + 1
        let frame = buildFrame(cmd: cmd, payload: payload, op: op)
        if Cmd.isSet(cmd) { setQueue.append((cmd, op, frame)); pump() } else { t.write(frame) }
    }

    /// Writes go one at a time: the next waits for the previous ack.
    private func pump() {
        guard inflight == nil, !setQueue.isEmpty, let t = transport else { return }
        let e = setQueue.removeFirst()
        let timer = Task { [weak self] in
            try? await Task.sleep(nanoseconds: 2_000_000_000)
            guard !Task.isCancelled else { return }
            self?.inflight = nil; self?.pump()
        }
        inflight = (e.cmd, e.op, timer)
        t.write(e.frame)
    }

    /// Reads are re-asked if the buds don't answer (they often miss the first few after connecting).
    func read(_ cmd: UInt16, _ payload: [UInt8] = []) {
        guard transport != nil else { return }
        pending[cmd]?.task.cancel()
        send(cmd, payload)
        let task = Task { [weak self] in
            for attempt in 2...4 {
                try? await Task.sleep(nanoseconds: 900_000_000)
                guard !Task.isCancelled, let self, self.pending[cmd] != nil else { return }
                if attempt == 4 { break }
                self.send(cmd, payload)
            }
            guard !Task.isCancelled else { return }
            self?.pending[cmd] = nil; self?.checkSynced()
        }
        pending[cmd] = (payload, 1, task)
    }

    private func checkSynced() { if startupSent && pending.isEmpty { syncing = false } }

    // MARK: receiving

    private func received(_ bytes: [UInt8]) {
        for f in reassembler.push(bytes) {
            if let e = inflight, f.cmd & 0x8000 == 0, f.cmd & 0x7FFF == e.cmd & 0x7FFF, f.op == e.op {
                e.timer.cancel(); inflight = nil; pump()
            }
            log.debug("rx \(String(f.cmd, radix: 16), privacy: .public) \(hexString(f.payload), privacy: .public)")
            let key = f.cmd | 0x8000
            if let p = pending.removeValue(forKey: key) { p.task.cancel(); checkSynced() }
            handle(key, f.payload)
        }
        onChange?()
    }

    private func handle(_ key: UInt16, _ p: [UInt8]) {
        switch key {
        case Cmd.battery, Cmd.pushBattery | 0x8000: readBattery(p)
        case Cmd.anc, Cmd.pushANC | 0x8000: readANC(p)
        case Cmd.eqMode:
            eq = p.first.flatMap { EQPreset(rawValue: Int($0)) }
            if eq == .custom { read(Cmd.customEQ) }
        case Cmd.customEQ:
            guard p.count >= 45 else { return }
            let lv = (0..<3).map { Int(readF32(Array(p[6+$0*13..<10+$0*13])).rounded()) }
            custom = [lv[2], lv[0], lv[1]]   // wire order: mid (peak), treble (high shelf), bass (low shelf)
        case Cmd.firmware: firmware = String(decoding: p, as: UTF8.self)
        case Cmd.inEar: if p.count > 2 { inEar = p[2] == 1 }
        case Cmd.latency: if let v = p.first { lowLag = v == 1 }
        case Cmd.gestures: readGestures(p)
        case Cmd.bass:
            guard p.count >= 2 else { return }
            bassOn = p[0] == 1
            bassLevel = threeStageBass ? max(0, [0, 5, 10].firstIndex(of: Int(p[1])) ?? 0) : max(1, Int(p[1]) / 2)
        case Cmd.spatial: spatial = (p.first ?? 0) != 0
        case Cmd.dualOn: dualOn = p.first == 1
        case Cmd.dualList: readDualList(p)
        case Cmd.pushDual | 0x8000: dualList = []; read(Cmd.dualList, [0])
        case Cmd.codec: codec = ["AAC", "LHDC", "LDAC"][min(Int(p.first ?? 0), 2)]
        case Cmd.pushFit | 0x8000: if p.count >= 2 { fit = (p[0], p[1]) }
        default: break
        }
    }

    private func readBattery(_ p: [UInt8]) {
        log.info("battery payload \(hexString(p), privacy: .public)")
        refreshingBattery = false
        guard let n = p.first else { return }
        var l: Battery?, r: Battery?, c: Battery?
        for i in 0..<Int(n) where 2 + i*2 < p.count {
            let v = p[2 + i*2], b = Battery(level: Int(v & 0x7F), charging: v & 0x80 != 0)
            switch p[1 + i*2] { case 2: l = b; case 3: r = b; case 4: c = b; default: break }
        }
        left = l; right = r
        // The case level is only reported while the buds are in it; keep the last known value otherwise.
        if let c {
            caseBattery = c; caseLive = true; caseSeen = Date()
            UserDefaults.standard.set(["level": c.level, "charging": c.charging, "seen": Date().timeIntervalSince1970] as [String: Any], forKey: "lastCase")
        } else {
            caseLive = false
        }
    }

    private func loadLastCase() {
        guard let d = UserDefaults.standard.dictionary(forKey: "lastCase"),
              let level = d["level"] as? Int, let seen = d["seen"] as? Double else { return }
        caseBattery = Battery(level: level, charging: false)
        caseSeen = Date(timeIntervalSince1970: seen)
        caseLive = false
    }

    private func readANC(_ p: [UInt8]) {
        var i = 0
        while i + 1 < p.count {
            let type = p[i], v = p[i+1]
            if type == 1 {
                if (1...4).contains(v) { ancMode = .nc; ancLevel = v }
                else if v == 0 || v == 5 { ancMode = .off }
                else if v == 7 || v == 0xFE { ancMode = .transparency }
            } else if type == 2, (1...4).contains(v) { ancLevel = v }
            i += 3
        }
    }

    private func readGestures(_ p: [UInt8]) {
        guard let n = p.first else { return }
        gestures = (0..<Int(n)).compactMap { i in
            let o = 1 + i*4
            return o + 3 < p.count ? GestureRecord(dev: p[o], btn: p[o+1], type: p[o+2], act: p[o+3]) : nil
        }
    }

    private func readDualList(_ p: [UInt8]) {
        guard p.count >= 3 else { return }
        var o = 3, added = false
        for _ in 0..<Int(p[2]) where o + 8 <= p.count {
            let flags = p[o], mac = Array(p[o+1..<o+7]), nl = Int(p[o+7] & 0x7F)
            guard o + 8 + nl <= p.count else { break }
            let d = DualDevice(mac: mac, name: String(decoding: p[o+8..<o+8+nl], as: UTF8.self),
                               isSelf: flags & 0xF0 != 0, connected: flags & 0x0F != 0)
            if let ix = dualList.firstIndex(where: { $0.mac == mac }) { dualList[ix] = d } else { dualList.append(d); added = true }
            o += 8 + nl
        }
        if added && dualList.count < 20 { read(Cmd.dualList, [UInt8(dualList.count)]) }
    }

    // MARK: actions

    func setANC(_ mode: ANCMode, level: UInt8? = nil) {
        let lv = level ?? ancLevel
        ancMode = mode; if mode == .nc { ancLevel = lv }
        send(Cmd.setANC, [1, mode == .off ? 5 : mode == .transparency ? 7 : lv, 0])
        onChange?()
    }

    func setEQ(_ p: EQPreset) {
        eq = p
        send(Cmd.setEQMode, [UInt8(p.rawValue), 0])
        if p == .custom { read(Cmd.customEQ) }
    }

    func sendCustomEQ() {
        let (bass, mid, treble) = (Float(custom[0]), Float(custom[1]), Float(custom[2]))
        let bands: [(UInt8, Float, Float, Float)] = [(1, mid, 980, 0.7), (2, treble, 6900, 1), (0, bass, 140, 0.8)]
        var pkt: [UInt8] = [UInt8(bands.count)] + f32le(-max(0, bass, mid, treble))
        for (t, g, fq, q) in bands { pkt += [t] + f32le(g) + f32le(fq) + f32le(q) }
        pkt += [UInt8](repeating: 0, count: bands.count * 3)
        send(Cmd.setCustomEQ, pkt)
    }

    func sendBass() {
        let wire = threeStageBass ? [0, 5, 10][min(max(bassLevel, 0), 2)] : bassLevel * 2
        send(Cmd.setBass, [bassOn ? 1 : 0, UInt8(wire)])
    }

    func setSpatial(_ on: Bool) { spatial = on; send(Cmd.setSpatial, on ? [1, 0] : [0, 0]) }
    func setInEar(_ on: Bool) { inEar = on; send(Cmd.setInEar, [1, 1, on ? 1 : 0]) }
    func setLowLag(_ on: Bool) { lowLag = on; send(Cmd.setLatency, [on ? 1 : 2, 0]) }
    func setDual(_ on: Bool) { dualOn = on; send(Cmd.setDualOn, [on ? 1 : 0]) }

    func toggleDualDevice(_ d: DualDevice) {
        send(Cmd.setDualConnect, [d.connected ? 0 : 1] + d.mac)
        Task { try? await Task.sleep(nanoseconds: 2_500_000_000); self.dualList = []; self.read(Cmd.dualList, [0]) }
    }

    /// side: 2 = left, 3 = right
    func ring(_ side: UInt8) {
        let on = !ringing.contains(side)
        if on { ringing.insert(side) } else { ringing.remove(side) }
        send(Cmd.ring, [side, on ? 1 : 0])
    }

    func startFitTest() { fit = nil; send(Cmd.fitTest, [1]) }

    func gestureAction(dev: UInt8, btn: UInt8, type: UInt8) -> UInt8? {
        gestures.first { $0.dev == dev && $0.btn == btn && $0.type == type }?.act
    }

    func setGesture(dev: UInt8, btn: UInt8, type: UInt8, act: UInt8) {
        send(Cmd.setGesture, [1, dev, btn, type, act])
        if let i = gestures.firstIndex(where: { $0.dev == dev && $0.btn == btn && $0.type == type }) { gestures[i].act = act }
        else { gestures.append(GestureRecord(dev: dev, btn: btn, type: type, act: act)) }
    }

    /// Ask the buds for fresh battery levels now (re-asked automatically if they miss it).
    func refreshBattery() {
        guard transport != nil, !refreshingBattery else { return }
        refreshingBattery = true
        read(Cmd.battery)
        Task { try? await Task.sleep(nanoseconds: 4_000_000_000); self.refreshingBattery = false }
    }

    func forgetModel() { UserDefaults.standard.removeObject(forKey: "variant") }

    /// Lowest earbud battery, for the menu bar label.
    var menuBarPercent: Int? { [left?.level, right?.level].compactMap { $0 }.min() }
}
