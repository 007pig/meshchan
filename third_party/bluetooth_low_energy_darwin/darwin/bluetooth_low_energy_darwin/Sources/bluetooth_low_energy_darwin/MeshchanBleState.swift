import Foundation

let meshchanBleCandidateLimit = 64

enum MeshchanBleFailure: String, Error {
    case operationFailed, authentication, unavailable, invalidState, aborted, invalidHandle, busy
    case protocolError = "protocol"
}

enum MeshchanBleAdapterState: String {
    case uninitialized, unknown, resetting, unsupported, unauthorized, poweredOff, poweredOn
}

enum MeshchanBleAuthorization: String {
    case notDetermined, restricted, denied, allowedAlways, unknown
}

enum MeshchanBleRelease: String {
    case pending, released, unknown
}

enum MeshchanBleSubmission: String {
    case submitted, notSubmitted, unknown
}

enum MeshchanBleTerminal: String {
    case connectFailed, disconnected, adapterLost
}

struct MeshchanBlePeer {
    let instance: Int64
    let name: String?
    let rssi: Int?
    let identity: UUID?

    init(instance: Int64, name: String?, rssi: Int?, identity: UUID? = nil) {
        self.instance = instance
        self.name = name
        // CoreBluetooth uses 127 when RSSI is unavailable.
        self.rssi = rssi == 127 ? nil : rssi
        self.identity = identity
    }
}

struct MeshchanBleGattService {
    let instance: Int64
    let uuid: String
    var characteristics: [MeshchanBleGattCharacteristic] = []
}

struct MeshchanBleGattCharacteristic {
    let instance: Int64
    let uuid: String
    let properties: UInt
    var notifying: Bool
}

struct MeshchanBleSource: Equatable {
    let generation: Int64
    let peripheral: Int64
}

struct MeshchanBleGattSource: Equatable {
    let connection: MeshchanBleSource
    let service: Int64
    let characteristic: Int64
}

struct MeshchanBleScanStop {
    let stopped: Bool
    let observerSettled: Bool

    static let released = Self(stopped: true, observerSettled: true)
}

enum MeshchanBleEvent {
    case adapter(MeshchanBleAdapterState, MeshchanBleAuthorization)
    case discovery(Int64, MeshchanBlePeer)
    case scanStopped(Int64, MeshchanBleScanStop)
    case connected(MeshchanBleSource)
    case terminal(MeshchanBleSource, MeshchanBleTerminal, Bool, MeshchanBleRelease, MeshchanBleFailure?)
    case notifyState(MeshchanBleGattSource, Bool, MeshchanBleFailure?)
    case notification(MeshchanBleGattSource, Bool, Data?, MeshchanBleFailure?)
    case servicesInvalidated(MeshchanBleSource, [Int64])
    case writeSubmission(MeshchanBleSource, Int64, MeshchanBleSubmission)
}

protocol MeshchanBleRadio: AnyObject {
    var adapterState: MeshchanBleAdapterState { get }
    var authorization: MeshchanBleAuthorization { get }
    var receivedState: Bool { get }
    var isScanning: Bool { get }
    func startScan(_ services: [String])
    func stopScan()
    func settleScanObserver()
    func discardPeers()
    func disableCallbacks()
    func arm(_ source: MeshchanBleSource) -> Bool
    func connect(_ source: MeshchanBleSource)
    func cancel(_ source: MeshchanBleSource)
    func clear(_ source: MeshchanBleSource)
    func discoverServices(_ source: MeshchanBleSource)
    func discoverCharacteristics(_ source: MeshchanBleSource, service: Int64)
    func isNotifying(_ source: MeshchanBleGattSource) -> Bool?
    func notify(_ source: MeshchanBleGattSource, enabled: Bool)
    func maximum(_ source: MeshchanBleSource, withResponse: Bool) -> Int?
    func write(_ source: MeshchanBleGattSource, value: Data) -> Bool
}

typealias MeshchanBleReply<Value> = (Result<Value, MeshchanBleFailure>) -> Void

// The App's native ownership and completion gate. Its caller and radio callbacks run
// on one serial queue. Methods passing a result may leave it pending on that queue.
final class MeshchanBleState {
    private enum ScanPhase: Equatable { case starting, running, stopping, stopped }
    private final class Scan {
        let generation: Int64
        let radio: MeshchanBleRadio
        var phase = ScanPhase.starting
        var startIssued = false
        var observedScanning = false
        var stopBeforeObservedScanning = false
        var candidates = Set<Int64>()
        let services: [String]
        var startReply: MeshchanBleReply<Void>?

        init(_ generation: Int64, radio: MeshchanBleRadio, services: [String],
             reply: @escaping MeshchanBleReply<Void>) {
            self.generation = generation
            self.radio = radio
            self.services = services
            self.startReply = reply
        }
    }

    private enum Phase: Equatable { case prepared, connecting, connected, closing, terminal }
    private final class Attempt {
        let source: MeshchanBleSource
        let radio: MeshchanBleRadio
        var phase = Phase.prepared
        var localRequested = false
        var cancelIssued = false
        var lateConnected = false
        var lateConnectCancelIssued = false
        var adapterLost = false
        var ioUsable = true
        var startedDiscovery = false
        var connectReply: MeshchanBleReply<Void>?
        var discovery: Discovery?
        var services: [MeshchanBleGattService] = []
        var notificationBindings = Set<Int64>()
        var notify: [Int64: NotifyOperation] = [:]
        var write: WriteOperation?
        var lastWrite = Int64(0)

        init(_ source: MeshchanBleSource, radio: MeshchanBleRadio) {
            self.source = source
            self.radio = radio
        }
    }

    private final class Discovery {
        var services: [MeshchanBleGattService]?
        var remaining = Set<Int64>()
        let reply: MeshchanBleReply<[MeshchanBleGattService]>

        init(_ reply: @escaping MeshchanBleReply<[MeshchanBleGattService]>) {
            self.reply = reply
        }
    }

    private struct NotifyOperation {
        let enabled: Bool
        let reply: MeshchanBleReply<Bool>
    }

    private struct WriteOperation {
        let characteristic: MeshchanBleGattSource
        let reply: MeshchanBleReply<Void>
    }

    private let makeRadio: (MeshchanBleState) -> MeshchanBleRadio
    private let emit: (MeshchanBleEvent) -> Void
    private var radio: MeshchanBleRadio?
    private var scan: Scan?
    private var attempt: Attempt?
    private var retired: (source: MeshchanBleSource, lastWrite: Int64)?
    private var lastScan = Int64(0)
    private var lastAttempt = Int64(0)

    init(makeRadio: @escaping (MeshchanBleState) -> MeshchanBleRadio,
         emit: @escaping (MeshchanBleEvent) -> Void) {
        self.makeRadio = makeRadio
        self.emit = emit
    }

    var adapterState: MeshchanBleAdapterState { radio?.adapterState ?? .uninitialized }
    var authorization: MeshchanBleAuthorization { radio?.authorization ?? .unknown }

    func activate() {
        if radio == nil { radio = makeRadio(self) }
    }

    func scanStart(_ generation: Int64, services: [String], reply: @escaping MeshchanBleReply<Void>) {
        guard let current = radio else { return reply(.failure(.invalidState)) }
        guard generation > lastScan else { return reply(.failure(.invalidHandle)) }
        guard attempt == nil, scan == nil || scan?.phase == .stopped else {
            return reply(.failure(.busy))
        }
        let scanRadio: MeshchanBleRadio
        if let prior = scan {
            // CoreBluetooth does not include a scan token in didDiscover. A
            // newly admitted scan gets a new callback source, so even a late
            // delivery from the previous manager cannot join the new list.
            prior.radio.disableCallbacks()
            scanRadio = makeRadio(self)
            radio = scanRadio
        } else {
            scanRadio = current
        }
        lastScan = generation
        let next = Scan(generation, radio: scanRadio, services: services, reply: reply)
        scan = next
        beginScanIfReady(next)
    }

    func scanStop(_ generation: Int64) -> Result<MeshchanBleScanStop, MeshchanBleFailure> {
        if let scan, scan.generation == generation { return .success(stop(scan)) }
        // A missing start acknowledgment cannot prove the method was never
        // delivered. While idle, explicitly fence this generation so a late
        // start cannot acquire a radio after the stop reply.
        guard generation >= lastScan, attempt == nil,
              scan == nil || scan?.phase == .stopped, radio?.isScanning != true
        else { return .failure(.invalidHandle) }
        if generation > lastScan {
            // The newer generation retires the old mapping even if its start
            // never arrived. Keep the stopped scan to rotate its radio on the
            // next start and fence callbacks from the old source.
            if let prior = scan {
                prior.candidates.removeAll()
                prior.radio.discardPeers()
            }
            lastScan = generation
            emit(.scanStopped(generation, .released))
        }
        return .success(.released)
    }

    func adapterChanged(_ sender: MeshchanBleRadio) {
        guard let radio, radio === sender else { return }
        emit(.adapter(sender.adapterState, sender.authorization))
        if let scan, scan.radio === sender {
            if scan.phase == .starting {
                if scan.startIssued && !available(sender) {
                    _ = stop(scan, startFailure: .unavailable)
                } else {
                    beginScanIfReady(scan)
                }
            } else if !available(sender) {
                scan.candidates.removeAll()
                sender.discardPeers()
                _ = stop(scan)
            } else if scan.phase == .stopping {
                scanStateChanged(sender)
            }
        }
        guard let attempt, attempt.radio === sender, attempt.phase != .terminal else { return }
        if !available(sender) {
            loseAdapter(attempt)
        } else if attempt.phase == .closing {
            requestCancel(attempt)
        }
    }

    func discovered(_ sender: MeshchanBleRadio, peer: () -> MeshchanBlePeer?) {
        guard let scan, scan.radio === sender else { return }
        scanStateChanged(sender)
        guard scan.phase == .running, let candidate = peer(),
              scan.candidates.contains(candidate.instance) || scan.candidates.count < meshchanBleCandidateLimit
        else { return }
        scan.candidates.insert(candidate.instance)
        emit(.discovery(scan.generation, candidate))
    }

    func scanStateChanged(_ sender: MeshchanBleRadio, observedScanning: Bool = false) {
        guard let scan, scan.radio === sender else { return }
        scan.observedScanning = scan.observedScanning || observedScanning || sender.isScanning
        switch scan.phase {
        case .starting:
            if scan.startIssued, sender.isScanning {
                scan.phase = .running
                let reply = scan.startReply
                scan.startReply = nil
                reply?(.success(()))
            } else if scan.startIssued && scan.observedScanning {
                _ = stop(scan, startFailure: .unavailable)
            }
        case .running:
            _ = finishScanStopIfStopped(scan)
        case .stopping:
            if scan.stopBeforeObservedScanning, sender.isScanning, available(sender) {
                scan.stopBeforeObservedScanning = false
                sender.stopScan()
            }
            _ = finishScanStopIfStopped(scan)
        case .stopped:
            break
        }
    }

    func createConnection(_ generation: Int64, scanGeneration: Int64,
                          peripheral: Int64) -> Result<Void, MeshchanBleFailure> {
        guard generation > lastAttempt else { return .failure(.invalidHandle) }
        guard attempt == nil else { return .failure(.busy) }
        guard scanGeneration == lastScan,
              let scan, scan.generation == scanGeneration, scan.phase == .stopped,
              scan.candidates.contains(peripheral) else { return .failure(.invalidHandle) }
        guard available(scan.radio) else { return .failure(.unavailable) }
        let source = MeshchanBleSource(generation: generation, peripheral: peripheral)
        guard scan.radio.arm(source) else { return .failure(.invalidHandle) }
        lastAttempt = generation
        attempt = Attempt(source, radio: scan.radio)
        return .success(())
    }

    func connect(_ generation: Int64, reply: @escaping MeshchanBleReply<Void>) {
        guard let attempt = matching(generation) else { return reply(.failure(.invalidHandle)) }
        guard attempt.phase == .prepared else { return reply(.failure(.invalidState)) }
        guard available(attempt.radio) else { return reply(.failure(.unavailable)) }
        attempt.phase = .connecting
        attempt.connectReply = reply
        attempt.radio.connect(attempt.source)
    }

    func connected(_ sender: MeshchanBleRadio, source: MeshchanBleSource) {
        guard let attempt = matching(sender, source: source) else { return }
        if attempt.phase == .closing {
            // The original cancel may have raced a successful native connect.
            // One cancel at that new boundary is sufficient; repeated callbacks
            // or caller retries cannot submit an unbounded series of cancels.
            attempt.lateConnected = true
            requestCancel(attempt)
            return
        }
        guard attempt.phase == .connecting else { return }
        attempt.phase = .connected
        let reply = attempt.connectReply
        attempt.connectReply = nil
        emit(.connected(source))
        reply?(.success(()))
    }

    func cancel(_ generation: Int64) -> MeshchanBleRelease {
        if retired?.source.generation == generation { return .released }
        guard let attempt = matching(generation) else { return .unknown }
        if attempt.phase == .terminal { return .released }
        let prepared = attempt.phase == .prepared
        attempt.localRequested = true
        attempt.phase = .closing
        if prepared {
            terminate(attempt, reason: .disconnected, error: nil)
            return .released
        }
        requestCancel(attempt)
        if attempt.phase == .terminal { return .released }
        return attempt.adapterLost ? .unknown : .pending
    }

    func retire(_ generation: Int64) -> MeshchanBleRelease {
        if retired?.source.generation == generation { return .released }
        guard let attempt = matching(generation) else {
            // A create whose reply or delivery was lost may never have
            // reached us. Fence this generation before confirming absence.
            lastAttempt = max(lastAttempt, generation)
            return .released
        }
        guard attempt.phase == .terminal else { return .unknown }
        retired = (attempt.source, attempt.lastWrite)
        self.attempt = nil
        return .released
    }

    func terminal(_ sender: MeshchanBleRadio, source: MeshchanBleSource,
                  reason: MeshchanBleTerminal, error: MeshchanBleFailure?) {
        guard let attempt = matching(sender, source: source),
              attempt.phase != .prepared, attempt.phase != .terminal else { return }
        terminate(attempt, reason: reason, error: error)
    }

    func discover(_ generation: Int64, reply: @escaping MeshchanBleReply<[MeshchanBleGattService]>) {
        guard let attempt = matching(generation) else { return reply(.failure(.invalidHandle)) }
        guard usable(attempt) else { return reply(.failure(.invalidState)) }
        guard !attempt.startedDiscovery else {
            return reply(.failure(attempt.discovery == nil ? .invalidState : .busy))
        }
        attempt.startedDiscovery = true
        attempt.discovery = Discovery(reply)
        attempt.radio.discoverServices(attempt.source)
    }

    func servicesDiscovered(_ sender: MeshchanBleRadio, source: MeshchanBleSource,
                            result: Result<[MeshchanBleGattService], MeshchanBleFailure>) {
        guard let attempt = matching(sender, source: source), let discovery = attempt.discovery,
              usable(attempt), discovery.services == nil else { return }
        switch result {
        case .failure(let error):
            failDiscovery(attempt, error)
        case .success(let services):
            discovery.services = services
            discovery.remaining = Set(services.map(\.instance))
            if services.isEmpty {
                finishDiscovery(attempt, discovery, services: services)
                return
            }
            for service in services { sender.discoverCharacteristics(source, service: service.instance) }
        }
    }

    func characteristicsDiscovered(_ sender: MeshchanBleRadio, source: MeshchanBleSource, service: Int64,
                                   result: Result<[MeshchanBleGattCharacteristic], MeshchanBleFailure>) {
        guard let attempt = matching(sender, source: source), let discovery = attempt.discovery,
              usable(attempt), discovery.remaining.remove(service) != nil,
              var services = discovery.services,
              let index = services.firstIndex(where: { $0.instance == service }) else { return }
        switch result {
        case .failure(let error):
            failDiscovery(attempt, error)
        case .success(let characteristics):
            services[index].characteristics = characteristics
            discovery.services = services
            if discovery.remaining.isEmpty { finishDiscovery(attempt, discovery, services: services) }
        }
    }

    func notify(_ generation: Int64, service: Int64, characteristic: Int64,
                enabled: Bool, reply: @escaping MeshchanBleReply<Bool>) {
        guard let attempt = matching(generation) else { return reply(.failure(.invalidHandle)) }
        let source = MeshchanBleGattSource(connection: attempt.source, service: service, characteristic: characteristic)
        guard let (service, characteristic) = indexes(source, attempt) else {
            return reply(.failure(.invalidHandle))
        }
        guard usable(attempt) else { return reply(.failure(.invalidState)) }
        guard attempt.notify[source.characteristic] == nil else { return reply(.failure(.busy)) }
        let current = attempt.services[service].characteristics[characteristic]
        // CBCharacteristicProperties.notify or .indicate.
        guard current.properties & 0x30 != 0 else { return reply(.failure(.invalidState)) }
        guard let actual = attempt.radio.isNotifying(source) else { return reply(.failure(.invalidHandle)) }
        attempt.services[service].characteristics[characteristic].notifying = actual
        if actual == enabled {
            if enabled { attempt.notificationBindings.insert(source.characteristic) }
            else { attempt.notificationBindings.remove(source.characteristic) }
            return reply(.success(actual))
        }
        attempt.notify[source.characteristic] = NotifyOperation(enabled: enabled, reply: reply)
        attempt.radio.notify(source, enabled: enabled)
    }

    func notifyChanged(_ sender: MeshchanBleRadio, source: MeshchanBleGattSource,
                       notifying: Bool, error: MeshchanBleFailure?) {
        guard let attempt = matching(sender, source: source.connection),
              let (service, characteristic) = indexes(source, attempt), attempt.phase != .terminal else { return }
        let wasNotifying = attempt.services[service].characteristics[characteristic].notifying
        attempt.services[service].characteristics[characteristic].notifying = notifying
        let pending = attempt.notify.removeValue(forKey: source.characteristic)
        let actualError = error ?? (pending.map { $0.enabled != notifying } == true ? .operationFailed : nil)
        if let pending, actualError == nil {
            if pending.enabled { attempt.notificationBindings.insert(source.characteristic) }
            else { attempt.notificationBindings.remove(source.characteristic) }
        }
        if actualError != nil || (pending == nil && wasNotifying && !notifying) {
            attempt.ioUsable = false
        }
        emit(.notifyState(source, notifying, actualError))
        if let actualError { pending?.reply(.failure(actualError)) }
        else { pending?.reply(.success(notifying)) }
    }

    func notified(_ sender: MeshchanBleRadio, source: MeshchanBleGattSource, notifying: Bool,
                  value: Data?, error: MeshchanBleFailure?) {
        guard let attempt = matching(sender, source: source.connection),
              let (service, characteristic) = indexes(source, attempt), attempt.phase != .terminal else { return }
        let pending = attempt.notify[source.characteristic]
        // The radio may stop notifying before confirming the local disable.
        // Only the notification-state callback settles that request.
        if pending?.enabled == false && !notifying { return }
        let enabling = pending?.enabled == true
        if !attempt.notificationBindings.contains(source.characteristic) {
            // A disabled binding stays retired until the radio reports it
            // notifying, which may happen before the enable-state callback.
            guard enabling, notifying else { return }
            attempt.notificationBindings.insert(source.characteristic)
        }
        let expected = attempt.services[service].characteristics[characteristic].notifying || enabling
        guard expected || notifying || error != nil else { return }
        // The production radio has no read operation. A missing value or
        // unexpected subscription loss is still evidence from this binding.
        let actualError = error ?? (value == nil ? .protocolError : nil)
        if actualError != nil || (expected && !notifying) {
            attempt.ioUsable = false
        } else if !usable(attempt) {
            return
        }
        let snapshot = value?.withUnsafeBytes { Data($0) }
        emit(.notification(source, notifying, snapshot, actualError))
    }

    func servicesInvalidated(_ sender: MeshchanBleRadio, source: MeshchanBleSource, services: [Int64]) {
        guard let attempt = matching(sender, source: source),
              attempt.phase == .connected || attempt.phase == .closing else { return }
        attempt.ioUsable = false
        emit(.servicesInvalidated(source, services))
        abortPending(attempt, connectError: .aborted)
    }

    func maximum(_ generation: Int64, withResponse: Bool) -> Result<Int, MeshchanBleFailure> {
        guard let attempt = matching(generation) else { return .failure(.invalidHandle) }
        guard usable(attempt), let maximum = attempt.radio.maximum(attempt.source, withResponse: withResponse) else {
            return .failure(.invalidState)
        }
        return .success(maximum)
    }

    func write(_ generation: Int64, service: Int64, characteristic: Int64, operation: Int64, value: Data,
               reply: @escaping MeshchanBleReply<Void>) {
        guard let attempt = matching(generation) else {
            // A write that reaches the native gate after retire still has
            // affirmative no-submission evidence while its fence is retained.
            if var retired, retired.source.generation == generation, operation > retired.lastWrite {
                retired.lastWrite = operation
                self.retired = retired
                emit(.writeSubmission(retired.source, operation, .notSubmitted))
            }
            return reply(.failure(.invalidHandle))
        }
        guard operation > attempt.lastWrite else { return reply(.failure(.invalidHandle)) }
        attempt.lastWrite = operation
        let source = MeshchanBleGattSource(connection: attempt.source, service: service, characteristic: characteristic)
        guard usable(attempt) else { return rejectWrite(attempt, operation: operation, error: .invalidState, reply: reply) }
        guard attempt.write == nil else { return rejectWrite(attempt, operation: operation, error: .busy, reply: reply) }
        guard let (service, characteristic) = indexes(source, attempt) else {
            return rejectWrite(attempt, operation: operation, error: .invalidHandle, reply: reply)
        }
        // CBCharacteristicProperties.write is the with-response capability.
        guard attempt.services[service].characteristics[characteristic].properties & 0x08 != 0 else {
            return rejectWrite(attempt, operation: operation, error: .invalidState, reply: reply)
        }
        guard let maximum = attempt.radio.maximum(attempt.source, withResponse: true), value.count <= maximum else {
            return rejectWrite(attempt, operation: operation, error: .invalidState, reply: reply)
        }
        attempt.write = WriteOperation(characteristic: source, reply: reply)
        if attempt.radio.write(source, value: value) {
            emit(.writeSubmission(attempt.source, operation, .submitted))
        } else {
            attempt.write = nil
            rejectWrite(attempt, operation: operation, error: .invalidHandle, reply: reply)
        }
    }

    func wrote(_ sender: MeshchanBleRadio, source: MeshchanBleGattSource, error: MeshchanBleFailure?) {
        guard let attempt = matching(sender, source: source.connection),
              let pending = attempt.write, pending.characteristic == source else { return }
        attempt.write = nil
        if let error { pending.reply(.failure(error)) }
        else { pending.reply(.success(())) }
    }

    func detach() {
        if let scan { _ = stop(scan) }
        if let attempt {
            _ = cancel(attempt.source.generation)
            abortPending(attempt, connectError: .aborted)
        }
        radio?.disableCallbacks()
    }

    private func available(_ radio: MeshchanBleRadio) -> Bool {
        radio.adapterState == .poweredOn && radio.authorization == .allowedAlways
    }

    private func beginScanIfReady(_ scan: Scan) {
        guard scan.radio.receivedState, !scan.startIssued else { return }
        if available(scan.radio) {
            scan.startIssued = true
            scan.radio.startScan(scan.services)
            scanStateChanged(scan.radio)
        } else if definitivelyUnavailable(scan.radio) {
            _ = stop(scan, startFailure: .unavailable)
        }
    }

    private func definitivelyUnavailable(_ radio: MeshchanBleRadio) -> Bool {
        radio.authorization == .denied || radio.authorization == .restricted
            || radio.adapterState == .poweredOff || radio.adapterState == .unsupported
            || (radio.adapterState == .unauthorized && radio.authorization != .notDetermined)
    }

    private func stop(_ scan: Scan, startFailure: MeshchanBleFailure = .aborted) -> MeshchanBleScanStop {
        if scan.phase == .stopped { return .released }
        if scan.phase != .stopping {
            scan.phase = .stopping
            if scan.startIssued {
                scan.stopBeforeObservedScanning = !scan.observedScanning && !scan.radio.isScanning
                scan.radio.stopScan()
            }
        }
        let reply = scan.startReply
        scan.startReply = nil
        let fact = finishScanStopIfStopped(scan)
        reply?(.failure(startFailure))
        return fact
    }

    private func finishScanStopIfStopped(_ scan: Scan) -> MeshchanBleScanStop {
        // A submitted scan can lose the adapter before CoreBluetooth reports
        // that it ever ran. Definitive loss plus a stopped radio settles that
        // generation, while a transitional state still needs a scan observation.
        let stopped = !scan.radio.isScanning
            && (!scan.startIssued || scan.observedScanning || definitivelyUnavailable(scan.radio))
        let fact = MeshchanBleScanStop(stopped: stopped, observerSettled: stopped)
        if stopped, scan.phase != .stopped {
            scan.phase = .stopped
            scan.radio.settleScanObserver()
            emit(.scanStopped(scan.generation, fact))
        }
        return fact
    }

    private func matching(_ generation: Int64) -> Attempt? {
        guard let attempt, attempt.source.generation == generation else { return nil }
        return attempt
    }

    private func matching(_ source: MeshchanBleSource) -> Attempt? {
        guard let attempt, attempt.source == source else { return nil }
        return attempt
    }

    private func matching(_ sender: MeshchanBleRadio, source: MeshchanBleSource) -> Attempt? {
        guard let attempt = matching(source), attempt.radio === sender else { return nil }
        return attempt
    }

    private func usable(_ attempt: Attempt) -> Bool {
        attempt.phase == .connected && attempt.ioUsable && available(attempt.radio)
    }

    private func indexes(_ source: MeshchanBleGattSource, _ attempt: Attempt) -> (Int, Int)? {
        guard let service = attempt.services.firstIndex(where: { $0.instance == source.service }),
              let characteristic = attempt.services[service].characteristics.firstIndex(where: {
                  $0.instance == source.characteristic
              }) else { return nil }
        return (service, characteristic)
    }

    private func requestCancel(_ attempt: Attempt) {
        guard available(attempt.radio) else { return }
        if attempt.lateConnected {
            guard !attempt.lateConnectCancelIssued else { return }
            attempt.lateConnectCancelIssued = true
        } else {
            guard !attempt.cancelIssued else { return }
        }
        attempt.cancelIssued = true
        attempt.radio.cancel(attempt.source)
    }

    private func loseAdapter(_ attempt: Attempt) {
        guard !attempt.adapterLost else { return }
        attempt.adapterLost = true
        if attempt.phase == .prepared {
            terminate(attempt, reason: .adapterLost, error: .unavailable)
            return
        }
        attempt.phase = .closing
        emit(.terminal(attempt.source, .adapterLost, attempt.localRequested, .unknown, .unavailable))
        abortPending(attempt, connectError: .unavailable)
    }

    private func terminate(_ attempt: Attempt, reason: MeshchanBleTerminal, error: MeshchanBleFailure?) {
        attempt.phase = .terminal
        attempt.radio.clear(attempt.source)
        // The terminal event is enqueued before any correlated operation error.
        emit(.terminal(attempt.source, reason, attempt.localRequested, .released, error))
        abortPending(attempt, connectError: error ?? .aborted)
        attempt.services = []
    }

    private func abortPending(_ attempt: Attempt, connectError: MeshchanBleFailure) {
        let connect = attempt.connectReply
        let discovery = attempt.discovery
        let notify = attempt.notify.values
        let write = attempt.write
        attempt.connectReply = nil
        attempt.discovery = nil
        attempt.notify = [:]
        attempt.write = nil
        connect?(.failure(connectError))
        discovery?.reply(.failure(.aborted))
        for operation in notify { operation.reply(.failure(.aborted)) }
        write?.reply(.failure(.aborted))
    }

    private func failDiscovery(_ attempt: Attempt, _ error: MeshchanBleFailure) {
        let pending = attempt.discovery
        attempt.ioUsable = false
        attempt.discovery = nil
        pending?.reply(.failure(error))
    }

    private func finishDiscovery(_ attempt: Attempt, _ discovery: Discovery, services: [MeshchanBleGattService]) {
        attempt.services = services
        attempt.notificationBindings = Set(services.flatMap(\.characteristics).filter(\.notifying).map(\.instance))
        attempt.discovery = nil
        discovery.reply(.success(services))
    }

    private func rejectWrite(_ attempt: Attempt, operation: Int64, error: MeshchanBleFailure,
                             reply: MeshchanBleReply<Void>) {
        emit(.writeSubmission(attempt.source, operation, .notSubmitted))
        reply(.failure(error))
    }
}
