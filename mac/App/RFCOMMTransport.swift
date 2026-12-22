import Foundation
import IOBluetooth

enum TransportError: LocalizedError {
    case noBuds, noService, openFailed(IOReturn)
    var errorDescription: String? {
        switch self {
        case .noBuds: return "No paired CMF Buds Pro 2 found. Pair them in System Settings → Bluetooth."
        case .noService: return "The buds didn't offer their control channel. Take them out of the case and try again."
        case .openFailed(let r): return "macOS refused the buds' control channel (0x\(String(UInt32(bitPattern: r), radix: 16))). Close other apps or browser tabs using the buds, then try again."
        }
    }
}

/// One RFCOMM channel to the buds. All callbacks arrive on the main run loop.
final class RFCOMMTransport: NSObject, IOBluetoothRFCOMMChannelDelegate {
    let device: IOBluetoothDevice
    private var channel: IOBluetoothRFCOMMChannel?
    private var openCont: CheckedContinuation<Void, Error>?
    private var sdpCont: CheckedContinuation<Void, Never>?
    var onData: (([UInt8]) -> Void)?
    var onClose: (() -> Void)?

    init(device: IOBluetoothDevice) { self.device = device }

    /// Paired devices that offer the buds' control service, connected ones first.
    static func candidates() -> [IOBluetoothDevice] {
        let paired = (IOBluetoothDevice.pairedDevices() as? [IOBluetoothDevice]) ?? []
        let uuid = IOBluetoothSDPUUID(bytes: BudsUUID.spp, length: 16)
        let buds = paired.filter { d in
            d.getServiceRecord(for: uuid) != nil || (d.name ?? "").localizedCaseInsensitiveContains("CMF Buds")
        }
        return buds.sorted { $0.isConnected() && !$1.isConnected() }
    }

    var isOpen: Bool { channel?.isOpen() ?? false }

    func open(service: [UInt8], attempts: Int = 5) async throws {
        let uuid: IOBluetoothSDPUUID = IOBluetoothSDPUUID(bytes: service, length: 16)
        var record = device.getServiceRecord(for: uuid)
        if record == nil {
            // Service list not cached yet: ask the buds for it.
            await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
                sdpCont = c
                if device.performSDPQuery(self, uuids: [uuid]) != kIOReturnSuccess { sdpCont = nil; c.resume() }
            }
            record = device.getServiceRecord(for: uuid)
        }
        guard let rec = record else { throw TransportError.noService }
        var chID: BluetoothRFCOMMChannelID = 0
        guard rec.getRFCOMMChannelID(&chID) == kIOReturnSuccess else { throw TransportError.noService }

        var lastErr: Error = TransportError.noService
        for i in 1...attempts {
            do {
                try await withCheckedThrowingContinuation { (c: CheckedContinuation<Void, Error>) in
                    openCont = c
                    var ch: IOBluetoothRFCOMMChannel?
                    let r = device.openRFCOMMChannelAsync(&ch, withChannelID: chID, delegate: self)
                    if r != kIOReturnSuccess { openCont = nil; c.resume(throwing: TransportError.openFailed(r)) }
                    else { channel = ch }
                }
                return
            } catch {
                lastErr = error
                channel = nil
                if i < attempts { try? await Task.sleep(nanoseconds: UInt64(1_500_000_000) * UInt64(i)) }
            }
        }
        throw lastErr
    }

    func write(_ bytes: [UInt8]) {
        guard let ch = channel, ch.isOpen() else { return }
        let mtu = max(Int(ch.getMTU()), 32)
        var offset = 0
        while offset < bytes.count {
            var chunk = Array(bytes[offset..<min(offset + mtu, bytes.count)])
            let r = chunk.withUnsafeMutableBytes { ch.writeSync($0.baseAddress, length: UInt16($0.count)) }
            if r != kIOReturnSuccess { NSLog("BudsDeck write failed 0x%x", r); return }
            offset += chunk.count
        }
    }

    func close() {
        channel?.setDelegate(nil)
        channel?.close()
        channel = nil
    }

    // MARK: IOBluetooth callbacks
    @objc func sdpQueryComplete(_ device: IOBluetoothDevice!, status: IOReturn) {
        sdpCont?.resume(); sdpCont = nil
    }
    func rfcommChannelOpenComplete(_ rfcommChannel: IOBluetoothRFCOMMChannel!, status error: IOReturn) {
        guard let c = openCont else { return }
        openCont = nil
        if error == kIOReturnSuccess { c.resume() } else { c.resume(throwing: TransportError.openFailed(error)) }
    }
    func rfcommChannelData(_ rfcommChannel: IOBluetoothRFCOMMChannel!, data dataPointer: UnsafeMutableRawPointer!, length dataLength: Int) {
        let bytes = Array(UnsafeRawBufferPointer(start: dataPointer, count: dataLength))
        onData?(bytes)
    }
    func rfcommChannelClosed(_ rfcommChannel: IOBluetoothRFCOMMChannel!) {
        if rfcommChannel === channel { channel = nil; onClose?() }
    }
}
