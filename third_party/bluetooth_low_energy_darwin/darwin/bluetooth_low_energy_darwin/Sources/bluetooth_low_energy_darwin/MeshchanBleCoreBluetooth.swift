import CoreBluetooth
import Foundation

enum MeshchanBleAllocations {
    // All manager factories and passive counters are accessed on the platform main queue.
    static var central = 0
    static var peripheral = 0
}

extension MeshchanBleFailure {
    static func project(_ error: Error?) -> MeshchanBleFailure? {
        guard let error else { return nil }
        let native = error as NSError
        if native.domain == CBATTErrorDomain {
            switch CBATTError.Code(rawValue: native.code) {
            case .insufficientAuthorization: return .peerAuthorization
            case .insufficientAuthentication,
                 .insufficientEncryptionKeySize, .insufficientEncryption:
                return .authentication
            case .invalidHandle: return .invalidHandle
            default: return .operationFailed
            }
        }
        if native.domain == CBErrorDomain {
            if #available(macOS 10.15, iOS 13.4, *),
               native.code == CBError.Code.peerRemovedPairingInformation.rawValue
                 || native.code == CBError.Code.encryptionTimedOut.rawValue {
                return .authentication
            }
            switch CBError.Code(rawValue: native.code) {
            case .operationCancelled: return .aborted
            case .invalidHandle, .unknownDevice: return .invalidHandle
            case .notConnected, .peripheralDisconnected: return .unavailable
            default: return .operationFailed
            }
        }
        return .operationFailed
    }
}

// This index belongs to one radio and uses CoreBluetooth identifiers only
// internally. It bounds both dictionaries before allocating a new handle.
final class MeshchanBlePeerIndex<Key: Hashable, Peer> {
    private(set) var peerIDs: [Key: Int64] = [:]
    private(set) var peers: [Int64: Peer] = [:]

    func retain(_ peer: Peer, key: Key, allocate: () -> Int64) -> Int64? {
        if let existing = peerIDs[key] {
            peers[existing] = peer
            return existing
        }
        guard peerIDs.count < meshchanBleCandidateLimit else { return nil }
        let instance = allocate()
        peerIDs[key] = instance
        peers[instance] = peer
        return instance
    }

    func discard() {
        peerIDs.removeAll()
        peers.removeAll()
    }
}

// One CBCentralManager identity is assigned to at most one scan. The same radio
// retains its discovered peers and may use them again only after a terminal fence.
final class MeshchanBleCoreBluetooth: NSObject, MeshchanBleRadio, CBCentralManagerDelegate {
    private final class Link {
        let source: MeshchanBleSource
        let peer: CBPeripheral
        let delegate: MeshchanBlePeripheralDelegate
        var services: [Int64: CBService] = [:]
        var serviceIDs: [ObjectIdentifier: Int64] = [:]
        var characteristics: [Int64: CBCharacteristic] = [:]
        var characteristicIDs: [ObjectIdentifier: Int64] = [:]

        init(source: MeshchanBleSource, peer: CBPeripheral, radio: MeshchanBleCoreBluetooth) {
            self.source = source
            self.peer = peer
            self.delegate = MeshchanBlePeripheralDelegate(source: source, radio: radio)
        }
    }

    private weak var owner: MeshchanBleState?
    private var central: CBCentralManager!
    private var scanObservation: NSKeyValueObservation?
    private let peerIndex = MeshchanBlePeerIndex<UUID, CBPeripheral>()
    private var nextInstance = Int64(0)
    private var link: Link?
    private(set) var receivedState = false
    private(set) var adapterState = MeshchanBleAdapterState.unknown
    private(set) var authorization = MeshchanBleAuthorization.unknown

    init(owner: MeshchanBleState) {
        self.owner = owner
        super.init()
        MeshchanBleAllocations.central += 1
        central = CBCentralManager(delegate: self, queue: .main,
                                   options: [CBCentralManagerOptionShowPowerAlertKey: false])
    }

    var isScanning: Bool { central.isScanning }

    func startScan(_ services: [String]) {
        scanObservation = central.observe(\.isScanning, options: [.new]) { [weak self] _, change in
            let observedScanning = change.newValue == true
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                self.owner?.scanStateChanged(self, observedScanning: observedScanning)
            }
        }
        let identifiers = services.isEmpty ? nil : services.map { CBUUID(string: $0) }
        central.scanForPeripherals(withServices: identifiers, options: [CBCentralManagerScanOptionAllowDuplicatesKey: true])
    }

    func stopScan() {
        central.stopScan()
    }

    func settleScanObserver() {
        scanObservation?.invalidate()
        scanObservation = nil
    }

    func discardPeers() {
        peerIndex.discard()
    }

    func disableCallbacks() {
        settleScanObserver()
        discardPeers()
        central.delegate = nil
        link?.peer.delegate = nil
    }

    func arm(_ source: MeshchanBleSource) -> Bool {
        guard link == nil, let peer = peerIndex.peers[source.peripheral],
              peer.state == .disconnected else { return false }
        let next = Link(source: source, peer: peer, radio: self)
        link = next
        peer.delegate = next.delegate
        return true
    }

    func connect(_ source: MeshchanBleSource) {
        guard let link = matching(source) else { return }
        central.connect(link.peer)
    }

    func cancel(_ source: MeshchanBleSource) {
        guard let link = matching(source) else { return }
        central.cancelPeripheralConnection(link.peer)
    }

    func clear(_ source: MeshchanBleSource) {
        guard let link = matching(source) else { return }
        link.peer.delegate = nil
        self.link = nil
    }

    func discoverServices(_ source: MeshchanBleSource) {
        guard let link = matching(source) else { return }
        link.peer.discoverServices(nil)
    }

    func discoverCharacteristics(_ source: MeshchanBleSource, service: Int64) {
        guard let link = matching(source), let service = link.services[service] else { return }
        link.peer.discoverCharacteristics(nil, for: service)
    }

    func isNotifying(_ source: MeshchanBleGattSource) -> Bool? {
        resolve(source)?.1.isNotifying
    }

    func notify(_ source: MeshchanBleGattSource, enabled: Bool) {
        guard let (link, characteristic) = resolve(source) else { return }
        link.peer.setNotifyValue(enabled, for: characteristic)
    }

    func maximum(_ source: MeshchanBleSource, withResponse: Bool) -> Int? {
        guard let link = matching(source), link.peer.state == .connected else { return nil }
        return link.peer.maximumWriteValueLength(for: withResponse ? .withResponse : .withoutResponse)
    }

    func write(_ source: MeshchanBleGattSource, value: Data) -> Bool {
        guard let (link, characteristic) = resolve(source), link.peer.state == .connected else { return false }
        link.peer.writeValue(value, for: characteristic, type: .withResponse)
        return true
    }

    func centralManagerDidUpdateState(_ central: CBCentralManager) {
        guard self.central === central else { return }
        receivedState = true
        switch central.state {
        case .unknown: adapterState = .unknown
        case .resetting: adapterState = .resetting
        case .unsupported: adapterState = .unsupported
        case .unauthorized: adapterState = .unauthorized
        case .poweredOff: adapterState = .poweredOff
        case .poweredOn: adapterState = .poweredOn
        @unknown default: adapterState = .unknown
        }
        let actualAuthorization: CBManagerAuthorization
        if #available(macOS 10.15, iOS 13.1, *) {
            actualAuthorization = CBManager.authorization
        } else {
            actualAuthorization = central.authorization
        }
        switch actualAuthorization {
        case .notDetermined: authorization = .notDetermined
        case .restricted: authorization = .restricted
        case .denied: authorization = .denied
        case .allowedAlways: authorization = .allowedAlways
        @unknown default: authorization = .unknown
        }
        owner?.adapterChanged(self)
    }

    func centralManager(_ central: CBCentralManager, didDiscover peripheral: CBPeripheral,
                        advertisementData: [String: Any], rssi RSSI: NSNumber) {
        guard self.central === central, central.isScanning else { return }
        owner?.discovered(self) {
            guard let instance = peerIndex.retain(peripheral, key: peripheral.identifier, allocate: allocateInstance)
            else { return nil }
            return MeshchanBlePeer(
                instance: instance,
                name: advertisementData[CBAdvertisementDataLocalNameKey] as? String ?? peripheral.name,
                rssi: RSSI.intValue,
                identity: peripheral.identifier
            )
        }
    }

    func centralManager(_ central: CBCentralManager, didConnect peripheral: CBPeripheral) {
        guard self.central === central, let link, link.peer === peripheral,
              peripheral.state == .connected else { return }
        owner?.connected(self, source: link.source)
    }

    func centralManager(_ central: CBCentralManager, didFailToConnect peripheral: CBPeripheral, error: Error?) {
        guard self.central === central, let link, link.peer === peripheral,
              peripheral.state == .disconnected else { return }
        owner?.terminal(self, source: link.source, reason: .connectFailed,
                        error: MeshchanBleFailure.project(error) ?? .operationFailed)
    }

    func centralManager(_ central: CBCentralManager, didDisconnectPeripheral peripheral: CBPeripheral, error: Error?) {
        // This terminal callback fences the single serialized CoreBluetooth
        // connection. Only after clear() can the same peer be armed again.
        guard self.central === central, let link, link.peer === peripheral,
              peripheral.state == .disconnected else { return }
        owner?.terminal(self, source: link.source, reason: .disconnected, error: MeshchanBleFailure.project(error))
    }

    fileprivate func servicesDiscovered(_ source: MeshchanBleSource, peer: CBPeripheral, error: Error?) {
        guard let link = matching(source), link.peer === peer else { return }
        if let failure = MeshchanBleFailure.project(error) {
            owner?.servicesDiscovered(self, source: source, result: .failure(failure))
            return
        }
        let services = (peer.services ?? []).map {
            MeshchanBleGattService(instance: serviceID($0, link: link), uuid: $0.uuid.uuidString)
        }
        owner?.servicesDiscovered(self, source: source, result: .success(services))
    }

    fileprivate func characteristicsDiscovered(_ source: MeshchanBleSource, peer: CBPeripheral,
                                               service: CBService, error: Error?) {
        guard let link = matching(source), link.peer === peer,
              let serviceID = link.serviceIDs[ObjectIdentifier(service)] else { return }
        if let failure = MeshchanBleFailure.project(error) {
            owner?.characteristicsDiscovered(self, source: source, service: serviceID, result: .failure(failure))
            return
        }
        let characteristics = (service.characteristics ?? []).map {
            MeshchanBleGattCharacteristic(instance: characteristicID($0, link: link), uuid: $0.uuid.uuidString,
                                           properties: $0.properties.rawValue, notifying: $0.isNotifying)
        }
        owner?.characteristicsDiscovered(self, source: source, service: serviceID, result: .success(characteristics))
    }

    fileprivate func notifyChanged(_ source: MeshchanBleSource, peer: CBPeripheral,
                                   characteristic: CBCharacteristic, error: Error?) {
        guard let origin = gattSource(source, peer: peer, characteristic: characteristic) else { return }
        owner?.notifyChanged(self, source: origin, notifying: characteristic.isNotifying,
                             error: MeshchanBleFailure.project(error))
    }

    fileprivate func notified(_ source: MeshchanBleSource, peer: CBPeripheral,
                              characteristic: CBCharacteristic, error: Error?) {
        guard let origin = gattSource(source, peer: peer, characteristic: characteristic) else { return }
        owner?.notified(self, source: origin, notifying: characteristic.isNotifying,
                        value: characteristic.value, error: MeshchanBleFailure.project(error))
    }

    fileprivate func wrote(_ source: MeshchanBleSource, peer: CBPeripheral,
                           characteristic: CBCharacteristic, error: Error?) {
        guard let origin = gattSource(source, peer: peer, characteristic: characteristic) else { return }
        owner?.wrote(self, source: origin, error: MeshchanBleFailure.project(error))
    }

    fileprivate func servicesInvalidated(_ source: MeshchanBleSource, peer: CBPeripheral, services: [CBService]) {
        guard let link = matching(source), link.peer === peer else { return }
        let invalidated = services.compactMap { link.serviceIDs[ObjectIdentifier($0)] }
        owner?.servicesInvalidated(self, source: source, services: invalidated)
    }

    private func matching(_ source: MeshchanBleSource) -> Link? {
        guard let link, link.source == source else { return nil }
        return link
    }

    private func resolve(_ source: MeshchanBleGattSource) -> (Link, CBCharacteristic)? {
        guard let link = matching(source.connection), let service = link.services[source.service],
              let characteristic = link.characteristics[source.characteristic],
              characteristic.service === service, service.peripheral === link.peer else { return nil }
        return (link, characteristic)
    }

    private func gattSource(_ source: MeshchanBleSource, peer: CBPeripheral,
                            characteristic: CBCharacteristic) -> MeshchanBleGattSource? {
        guard let link = matching(source), link.peer === peer,
              let service = characteristic.service, service.peripheral === peer,
              let serviceID = link.serviceIDs[ObjectIdentifier(service)],
              let characteristicID = link.characteristicIDs[ObjectIdentifier(characteristic)] else { return nil }
        return MeshchanBleGattSource(connection: source, service: serviceID, characteristic: characteristicID)
    }

    private func allocateInstance() -> Int64 {
        nextInstance += 1
        return nextInstance
    }

    private func serviceID(_ service: CBService, link: Link) -> Int64 {
        let key = ObjectIdentifier(service)
        if let existing = link.serviceIDs[key] { return existing }
        let instance = allocateInstance()
        link.serviceIDs[key] = instance
        link.services[instance] = service
        return instance
    }

    private func characteristicID(_ characteristic: CBCharacteristic, link: Link) -> Int64 {
        let key = ObjectIdentifier(characteristic)
        if let existing = link.characteristicIDs[key] { return existing }
        let instance = allocateInstance()
        link.characteristicIDs[key] = instance
        link.characteristics[instance] = characteristic
        return instance
    }
}

// Deliver the attempt identity from the installed peripheral delegate. An old
// delegate queued during teardown never observes the next attempt's identity.
private final class MeshchanBlePeripheralDelegate: NSObject, CBPeripheralDelegate {
    private let source: MeshchanBleSource
    private weak var radio: MeshchanBleCoreBluetooth?

    init(source: MeshchanBleSource, radio: MeshchanBleCoreBluetooth) {
        self.source = source
        self.radio = radio
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverServices error: Error?) {
        radio?.servicesDiscovered(source, peer: peripheral, error: error)
    }

    func peripheral(_ peripheral: CBPeripheral, didDiscoverCharacteristicsFor service: CBService, error: Error?) {
        radio?.characteristicsDiscovered(source, peer: peripheral, service: service, error: error)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateNotificationStateFor characteristic: CBCharacteristic,
                    error: Error?) {
        radio?.notifyChanged(source, peer: peripheral, characteristic: characteristic, error: error)
    }

    func peripheral(_ peripheral: CBPeripheral, didUpdateValueFor characteristic: CBCharacteristic, error: Error?) {
        radio?.notified(source, peer: peripheral, characteristic: characteristic, error: error)
    }

    func peripheral(_ peripheral: CBPeripheral, didWriteValueFor characteristic: CBCharacteristic, error: Error?) {
        radio?.wrote(source, peer: peripheral, characteristic: characteristic, error: error)
    }

    func peripheral(_ peripheral: CBPeripheral, didModifyServices invalidatedServices: [CBService]) {
        radio?.servicesInvalidated(source, peer: peripheral, services: invalidatedServices)
    }
}
