import CoreBluetooth
import FlutterMacOS
import Foundation

private func require(_ condition: @autoclosure () -> Bool, _ message: String) {
    if !condition() { fatalError(message) }
}

private final class Reply {
    var count = 0
    var value: Any?
    var error: FlutterError? { value as? FlutterError }
}

private final class TestMessenger: NSObject, FlutterBinaryMessenger {
    private let codec = FlutterStandardMethodCodec.sharedInstance()
    private var handler: FlutterBinaryMessageHandler?
    var events: [[String: Any]] = []
    var timeline: [String] = []

    func send(onChannel channel: String, message: Data?) {
        send(onChannel: channel, message: message, binaryReply: nil)
    }

    func send(onChannel channel: String, message: Data?, binaryReply callback: FlutterBinaryReply?) {
        require(channel == "meshchan/ble_backend", "Unexpected native channel")
        let call = codec.decodeMethodCall(message!)
        require(call.method == "event", "Unexpected native callback")
        let fields = call.arguments as! [String: Any]
        require(fields["version"] as? Int64 == 1, "Invalid native event version")
        require(fields["sequence"] as? Int64 == Int64(events.count + 1), "Native events must be ordered")
        events.append(fields)
        timeline.append("event." + (fields["type"] as! String))
        callback?(nil)
    }

    func setMessageHandlerOnChannel(_ channel: String,
                                    binaryMessageHandler handler: FlutterBinaryMessageHandler?) -> FlutterBinaryMessengerConnection {
        require(channel == "meshchan/ble_backend", "Unexpected handler channel")
        self.handler = handler
        return 1
    }

    func cleanUpConnection(_ connection: FlutterBinaryMessengerConnection) {
        handler = nil
    }

    func call(_ method: String, _ suppliedFields: [String: Any] = [:]) -> Reply {
        queue(method, suppliedFields)()
    }

    func queue(_ method: String, _ suppliedFields: [String: Any],
               receive: @escaping (@escaping () -> Void) -> Void = { $0() }) -> () -> Reply {
        var fields = ["version": 1] as [String: Any]
        fields.merge(suppliedFields) { _, override in override }
        let message = codec.encode(FlutterMethodCall(methodName: method, arguments: fields))
        return { [self] in
            let reply = Reply()
            handler!(message) { [self] data in
                receive { [self] in
                    reply.count += 1
                    reply.value = data.map(codec.decodeEnvelope) ?? nil
                    timeline.append("reply." + method)
                }
            }
            return reply
        }
    }

    func events(of type: String) -> [[String: Any]] {
        events.filter { $0["type"] as? String == type }
    }
}

private final class TestRadio: MeshchanBleRadio {
    weak var owner: MeshchanBleState?
    var receivedState = false
    var adapterState = MeshchanBleAdapterState.unknown
    var authorization = MeshchanBleAuthorization.unknown
    var isScanning = false
    var deferStart = false
    var deferStop = false
    var startCalls = 0
    var stopCalls = 0
    var observerSettlements = 0
    var peerReads = 0
    var peerDiscards = 0
    var scanServices: [String] = []
    var callbacksDisabled = false
    var source: MeshchanBleSource?
    var armCalls = 0
    var connectCalls = 0
    var cancelCalls = 0
    var discoverServicesCalls = 0
    var pendingServices: [Int64] = []
    var onDiscoverCharacteristics: (() -> Void)?
    var notifying = false
    var notifyCalls = 0
    var maximumCalls = 0
    var acceptWrite = true
    var submitted: [Data] = []

    init(owner: MeshchanBleState) { self.owner = owner }

    func adapter(_ state: MeshchanBleAdapterState, _ authorization: MeshchanBleAuthorization) {
        receivedState = true
        adapterState = state
        self.authorization = authorization
        owner?.adapterChanged(self)
    }

    func scanning(_ running: Bool, observedScanning: Bool = false) {
        isScanning = running
        owner?.scanStateChanged(self, observedScanning: observedScanning)
    }

    func startScan(_ services: [String]) {
        startCalls += 1
        scanServices = services
        if !deferStart { isScanning = true }
    }

    func stopScan() {
        stopCalls += 1
        if !deferStop { isScanning = false }
    }

    func settleScanObserver() { observerSettlements += 1 }
    func discardPeers() { peerDiscards += 1 }
    func disableCallbacks() { callbacksDisabled = true }
    func arm(_ source: MeshchanBleSource) -> Bool {
        armCalls += 1
        self.source = source
        return true
    }
    func connect(_ source: MeshchanBleSource) { connectCalls += 1 }
    func cancel(_ source: MeshchanBleSource) { cancelCalls += 1 }
    func clear(_ source: MeshchanBleSource) { self.source = nil; notifying = false }
    func discoverServices(_ source: MeshchanBleSource) { discoverServicesCalls += 1 }
    func discoverCharacteristics(_ source: MeshchanBleSource, service: Int64) {
        pendingServices.append(service)
        onDiscoverCharacteristics?()
    }
    func isNotifying(_ source: MeshchanBleGattSource) -> Bool? { notifying }
    func notify(_ source: MeshchanBleGattSource, enabled: Bool) { notifyCalls += 1 }
    func maximum(_ source: MeshchanBleSource, withResponse: Bool) -> Int? {
        maximumCalls += 1
        return withResponse ? 190 : 20
    }

    func write(_ source: MeshchanBleGattSource, value: Data) -> Bool {
        guard acceptWrite else { return false }
        submitted.append(value)
        return true
    }

    func found(_ peer: Int64, rssi: Int? = -52, identity: UUID? = nil) {
        owner?.discovered(self) {
            peerReads += 1
            return MeshchanBlePeer(instance: peer, name: "fixture-private-name", rssi: rssi, identity: identity)
        }
    }

    func connected(_ source: MeshchanBleSource) { owner?.connected(self, source: source) }

    func terminate(_ source: MeshchanBleSource, _ reason: MeshchanBleTerminal = .disconnected,
                   _ error: MeshchanBleFailure? = nil) {
        owner?.terminal(self, source: source, reason: reason, error: error)
    }

    func serviceDiscovery(_ source: MeshchanBleSource, _ result: Result<[MeshchanBleGattService], MeshchanBleFailure>
                          = .success([MeshchanBleGattService(instance: 5, uuid: "180F")])) {
        owner?.servicesDiscovered(self, source: source, result: result)
    }

    func characteristicDiscovery(_ source: MeshchanBleSource, service: Int64 = 5,
                                 result: Result<[MeshchanBleGattCharacteristic], MeshchanBleFailure> = .success([
                                     MeshchanBleGattCharacteristic(instance: 6, uuid: "2A19", properties: 0x18,
                                                                   notifying: false)
                                 ])) {
        owner?.characteristicsDiscovered(self, source: source, service: service, result: result)
    }

    func notifyChanged(_ source: MeshchanBleGattSource, _ actual: Bool, _ error: MeshchanBleFailure? = nil) {
        notifying = actual
        owner?.notifyChanged(self, source: source, notifying: actual, error: error)
    }

    func received(_ source: MeshchanBleGattSource, _ bytes: Data?, _ error: MeshchanBleFailure? = nil) {
        owner?.notified(self, source: source, notifying: notifying, value: bytes, error: error)
    }

    func wrote(_ source: MeshchanBleGattSource, _ error: MeshchanBleFailure? = nil) {
        owner?.wrote(self, source: source, error: error)
    }

    func invalidated(_ source: MeshchanBleSource) {
        owner?.servicesInvalidated(self, source: source, services: [5])
    }
}

private struct DispatchReceipt: Equatable {
    let token: Int64
    let address: Int

    init(_ reply: Reply, generation: Int64) {
        guard reply.count == 1, let fields = reply.value as? [String: Any],
              fields["version"] as? Int64 == 1, fields["generation"] as? Int64 == generation,
              let token = fields["dispatchToken"] as? Int64, token > 0,
              let address = fields["fenceDispatchAddress"] as? Int, address > 0 else {
            fatalError("Missing versioned dispatch fence receipt")
        }
        self.token = token
        self.address = address
    }

    func stop() {
        unsafeBitCast(address, to: (@convention(c) (Int64) -> Void).self)(token)
    }
}

private final class Fixture {
    let messenger = TestMessenger()
    private(set) var radios: [TestRadio] = []
    var nowMicros = Int64(1) << 40
    private lazy var channel = MeshchanBleChannel(messenger, nowMicros: { [unowned self] in nowMicros }) { [weak self] owner in
        let radio = TestRadio(owner: owner)
        self!.radios.append(radio)
        return radio
    }
    var radio: TestRadio { radios.last! }
    let scanGeneration = Int64(1) << 34
    let peer = Int64(1) << 36

    init() { _ = channel }

    func scan() {
        _ = messenger.call("activate")
        radio.adapter(.poweredOn, .allowedAlways)
        require(messenger.call("scanStart", ["generation": scanGeneration, "services": ["180F"]]).count == 1,
                "Powered scan did not start")
        radio.found(peer)
        let stop = messenger.call("scanStop", ["generation": scanGeneration]).value as? [String: Any]
        require(stop?["observerSettled"] as? Bool == true, "Scan observer did not settle")
    }

    func prepare(_ generation: Int64) -> MeshchanBleSource {
        prepareWithStop(generation).source
    }

    func prepareWithStop(_ generation: Int64) -> (source: MeshchanBleSource, stop: () -> Void) {
        let reservation = reserve(generation)
        let prepared = DispatchReceipt(create(generation, token: reservation.token), generation: generation)
        require(prepared == reservation, "The prepared connection changed its dispatch fence")
        return (MeshchanBleSource(generation: generation, peripheral: peer), reservation.stop)
    }

    func reserve(_ generation: Int64) -> DispatchReceipt {
        DispatchReceipt(messenger.call("reserveDispatchFence", ["generation": generation]), generation: generation)
    }

    func create(_ generation: Int64, _ fields: [String: Any] = [:], token: Int64? = nil) -> Reply {
        messenger.call("createConnection", createArguments(generation, token: token ?? reserve(generation).token, fields))
    }

    func createArguments(_ generation: Int64, token: Int64, _ fields: [String: Any] = [:]) -> [String: Any] {
        [
            "generation": generation, "scanGeneration": scanGeneration, "peripheral": peer, "dispatchToken": token,
        ].merging(fields) { _, override in override }
    }

    func open(_ generation: Int64) -> MeshchanBleSource {
        let source = prepare(generation)
        connect(source)
        return source
    }

    func connect(_ source: MeshchanBleSource) {
        let reply = forSource("connect", source)
        require(reply.count == 0, "Connect returned before actual success")
        radio.connected(source)
        require(reply.count == 1 && reply.error == nil, "Connect did not report actual success")
    }

    func forSource(_ method: String, _ source: MeshchanBleSource,
                   _ fields: [String: Any] = [:]) -> Reply {
        var args = fields
        args["generation"] = source.generation
        return messenger.call(method, args)
    }

    func gatt(_ source: MeshchanBleSource) -> MeshchanBleGattSource {
        let servicesReply = forSource("discoverServices", source)
        radio.serviceDiscovery(source)
        require(servicesReply.count == 1 && servicesReply.error == nil && servicesReply.value == nil,
                "Service discovery did not return a null result")
        let characteristicsReply = forSource("discoverCharacteristics", source)
        radio.characteristicDiscovery(source)
        let services = characteristicsReply.value as? [[String: Any]]
        let characteristics = services?.first?["characteristics"] as? [[String: Any]]
        require(characteristics?.first?["properties"] as? Int64 == 0x18, "Discovered properties did not round-trip")
        return MeshchanBleGattSource(connection: source, service: 5, characteristic: 6)
    }

    func forGatt(_ method: String, _ source: MeshchanBleGattSource,
                 _ fields: [String: Any] = [:]) -> Reply {
        var args = fields
        args["service"] = source.service
        args["characteristic"] = source.characteristic
        return forSource(method, source.connection, args)
    }
}

private func passiveAndScan() {
    let fixture = Fixture()
    let messenger = fixture.messenger
    let passive = messenger.call("snapshot").value as? [String: Any]
    require(passive?["state"] as? String == "uninitialized", "Passive snapshot did not start uninitialized")
    require(passive?["centralAllocations"] as? Int64 == 0 && passive?["peripheralAllocations"] as? Int64 == 0,
            "Registering or reading the channel allocated Bluetooth")
    require(fixture.radios.isEmpty, "A passive call acquired a production radio")
    require(messenger.call("snapshot", ["version": true]).error?.code == "protocol", "A boolean version was accepted")
    _ = messenger.call("activate")
    _ = messenger.call("activate")
    require(fixture.radios.count == 1, "Activate created more than one radio")
    let prior = fixture.radio
    prior.deferStart = true
    prior.deferStop = true
    let generation = fixture.scanGeneration
    let start = messenger.call("scanStart", ["generation": generation, "services": ["180F"]])
    prior.adapter(.unknown, .notDetermined)
    prior.adapter(.resetting, .allowedAlways)
    require(start.count == 0 && prior.startCalls == 0, "Scan started before the radio became usable")
    prior.adapter(.poweredOn, .allowedAlways)
    require(start.count == 0 && prior.startCalls == 1, "Scan request was mistaken for a scanning observation")
    prior.scanning(true)
    let peerIdentity = UUID()
    prior.found(fixture.peer, identity: peerIdentity)
    require(start.count == 1 && start.error == nil, "Scan observation did not settle start")
    require(messenger.events(of: "discovery").last?["generation"] as? Int64 == generation, "64-bit scan source lost")
    require(messenger.events(of: "discovery").last?["peerIdentity"] as? String == peerIdentity.uuidString,
            "The discovery event lost native peer identity")
    let stop = messenger.call("scanStop", ["generation": generation]).value as? [String: Any]
    require(stop?["stopped"] as? Bool == false && stop?["observerSettled"] as? Bool == false,
            "Native stop request was treated as proof")
    _ = messenger.call("scanStop", ["generation": generation])
    require(prior.stopCalls == 1, "Repeated scan stop issued another radio operation")
    prior.found(fixture.peer + 1)
    prior.scanning(false)
    require(prior.observerSettlements == 1, "The stopped generation's native observer did not settle")
    let next = messenger.call("scanStart", ["generation": generation + 1, "services": []])
    require(prior.callbacksDisabled && fixture.radios.count == 2, "New scan reused the old callback source")
    fixture.radio.adapter(.poweredOn, .allowedAlways)
    prior.found(fixture.peer + 1)
    fixture.radio.found(fixture.peer + 2, identity: peerIdentity)
    require(next.count == 1 && messenger.events(of: "discovery").count == 2, "A late discovery leaked into the next scan")
    require(messenger.events(of: "discovery").last?["generation"] as? Int64 == generation + 1,
            "New scan event lost its source")
    require(messenger.events(of: "discovery").last?["peerIdentity"] as? String == peerIdentity.uuidString,
            "A new scan handle changed the identity of the same peer")

    let another = Fixture()
    _ = another.messenger.call("activate")
    another.radio.adapter(.poweredOn, .allowedAlways)
    another.radio.deferStart = true
    let early = another.messenger.call("scanStart", ["generation": generation, "services": []])
    let earlyStop = another.messenger.call("scanStop", ["generation": generation]).value as? [String: Any]
    require(early.error?.code == "aborted" && earlyStop?["observerSettled"] as? Bool == false,
            "Stop raced a native scan submission that had never been observed")
    another.radio.scanning(false, observedScanning: true)
    require(another.radio.observerSettlements == 1, "Queued scan observation could not settle stop")

    let deferred = Fixture()
    let deferredMessenger = deferred.messenger
    _ = deferredMessenger.call("activate")
    let deferredRadio = deferred.radio
    deferredRadio.deferStart = true
    deferredRadio.deferStop = true
    deferredRadio.adapter(.poweredOn, .allowedAlways)
    let deferredStart = deferredMessenger.call("scanStart", ["generation": generation, "services": []])
    _ = deferredMessenger.call("scanStop", ["generation": generation])
    require(deferredStart.error?.code == "aborted" && deferredRadio.stopCalls == 1,
            "Stop did not cancel the pending start")
    deferredRadio.scanning(true)
    require(deferredRadio.stopCalls == 2 && deferredRadio.observerSettlements == 0,
            "The first active observation after Stop did not issue another Stop")
    deferredRadio.found(deferred.peer)
    deferredRadio.scanning(true)
    _ = deferredMessenger.call("scanStop", ["generation": generation])
    require(deferredRadio.stopCalls == 2 && deferredMessenger.events(of: "discovery").isEmpty,
            "Late callbacks repeated Stop or emitted a retired discovery")
    deferredRadio.scanning(false)
    require(deferredRadio.observerSettlements == 1, "The late-start scan did not settle on observed stop")
    let restart = deferredMessenger.call("scanStart", ["generation": generation + 1, "services": []])
    deferred.radio.adapter(.poweredOn, .allowedAlways)
    require(restart.count == 1 && restart.error == nil && deferredRadio.callbacksDisabled,
            "The late-start scan blocked a subsequent scan")

    let interrupted = Fixture()
    let interruptedMessenger = interrupted.messenger
    _ = interruptedMessenger.call("activate")
    let interruptedRadio = interrupted.radio
    interruptedRadio.deferStart = true
    interruptedRadio.adapter(.poweredOn, .allowedAlways)
    let waiting = interruptedMessenger.call("scanStart", ["generation": generation, "services": []])
    interruptedRadio.adapter(.resetting, .unknown)
    require(waiting.error?.code == "unavailable" && interruptedRadio.observerSettlements == 0,
            "A transitional adapter state proved stop before a submitted scan was observed")
    interruptedRadio.adapter(.poweredOff, .allowedAlways)
    let settled = interruptedMessenger.call("scanStop", ["generation": generation]).value as? [String: Any]
    require(settled?["stopped"] as? Bool == true && settled?["observerSettled"] as? Bool == true
            && interruptedRadio.observerSettlements == 1 && interruptedRadio.stopCalls == 1,
            "Definitive power loss did not settle the unobserved scan")
    interruptedRadio.adapter(.poweredOn, .allowedAlways)
    let retry = interruptedMessenger.call("scanStart", ["generation": generation + 1, "services": []])
    require(interruptedRadio.callbacksDisabled && interrupted.radios.count == 2,
            "Scan retry did not retire the interrupted callback source")
    interrupted.radio.adapter(.poweredOn, .allowedAlways)
    interruptedRadio.found(interrupted.peer)
    interrupted.radio.found(interrupted.peer)
    let discoveries = interruptedMessenger.events(of: "discovery")
    require(retry.count == 1 && retry.error == nil && discoveries.count == 1
            && discoveries.first?["generation"] as? Int64 == generation + 1,
            "The interrupted callback source affected the next scan")
}

private func boundedCandidates() {
    let index = MeshchanBlePeerIndex<Int, String>()
    var allocated: Int64 = 0
    func allocate() -> Int64 {
        allocated += 1
        return allocated
    }

    for key in 1...64 {
        require(index.retain("same name", key: key, allocate: allocate) == Int64(key),
                "The production peer index merged distinct identities")
    }
    require(index.retain("extra", key: 65, allocate: allocate) == nil && allocated == 64,
            "The production peer index allocated a handle past capacity")
    require(index.retain("updated", key: 1, allocate: allocate) == 1 && index.peers[1] == "updated",
            "The production peer index stopped updating retained identities")
    require(index.peerIDs.count == 64 && index.peers.count == 64, "A production peer map exceeded capacity")
    index.discard()
    require(index.peerIDs.isEmpty && index.peers.isEmpty, "Invalidation left production peers retained")

    let fixture = Fixture()
    let messenger = fixture.messenger
    let generation = fixture.scanGeneration
    let filter = ["6E400001-B5A3-F393-E0A9-E50E24DCCA9E"]
    _ = messenger.call("activate")
    let first = fixture.radio
    first.adapter(.poweredOn, .allowedAlways)
    let start = messenger.call("scanStart", ["generation": generation, "services": filter])
    require(start.count == 1 && start.error == nil && first.scanServices == filter,
            "The Companion filter did not reach the radio unchanged")
    for handle in 1...65 { first.found(Int64(handle)) }
    first.found(1, rssi: 127)
    let discoveries = messenger.events(of: "discovery")
    require(discoveries.count == 65 && discoveries.dropLast().last?["peripheral"] as? Int64 == 64,
            "The native state/channel candidate set exceeded capacity")
    require(discoveries.first?["rssi"] as? Int == -52, "A measured RSSI was lost")
    require(discoveries.last?["peripheral"] as? Int64 == 1 && discoveries.last?["rssi"] == nil,
            "An unavailable RSSI was published as a measurement on a retained candidate")
    _ = messenger.call("scanStop", ["generation": generation])
    first.found(64)
    require(first.peerReads == 66 && first.peerDiscards == 0,
            "Normal stop admitted another discovery or discarded valid peers")

    let accepted = fixture.create(1, ["peripheral": 64])
    require(accepted.error == nil && (accepted.value as? [String: Any])?["dispatchToken"] is Int64,
            "Normal stop lost the candidate mapping")
    require(messenger.call("cancel", ["generation": 1]).value as? String == "released", "Unopened attempt leaked")
    _ = messenger.call("retire", ["generation": 1])
    let extra = fixture.create(2, ["peripheral": 65])
    require((extra.value as? [String: Any])?["rejected"] as? String == "invalidHandle",
            "An overflow observation entered the native candidate set")
    first.adapter(.poweredOff, .allowedAlways)
    first.adapter(.poweredOn, .allowedAlways)
    let invalid = fixture.create(3, ["peripheral": 64])
    require(first.peerDiscards == 1 && (invalid.value as? [String: Any])?["rejected"] as? String == "invalidHandle",
            "Adapter loss or recovery retained stale native peers")

    let next = messenger.call("scanStart", ["generation": generation + 1, "services": filter])
    let second = fixture.radio
    second.adapter(.poweredOn, .allowedAlways)
    first.found(1)
    for handle in 1...65 { second.found(Int64(handle)) }
    let latest = messenger.events(of: "discovery").suffix(64)
    require(next.count == 1 && latest.count == 64 && latest.allSatisfy {
        $0["generation"] as? Int64 == generation + 1
    } && first.peerReads == 66, "A new generation did not get a fresh candidate set")
}

private func scanGenerationFence() {
    let fixture = Fixture()
    let messenger = fixture.messenger
    let generation = fixture.scanGeneration
    func start(_ scan: Int64) -> Reply {
        messenger.call("scanStart", ["generation": scan, "services": ["180F"]])
    }
    func stop(_ scan: Int64) -> Reply {
        messenger.call("scanStop", ["generation": scan])
    }

    let fence = stop(generation).value as? [String: Any]
    require(fence?["stopped"] as? Bool == true && fence?["observerSettled"] as? Bool == true
            && fixture.radios.isEmpty, "Fencing a missed start did not prove passive release")
    require(messenger.events(of: "scanStopped").last?["generation"] as? Int64 == generation,
            "The asynchronous native fence proof lost its generation")
    _ = stop(generation)
    require(messenger.events(of: "scanStopped").count == 1 && stop(generation - 1).error?.code == "invalidHandle",
            "A duplicate fence published another event or grandfathered an older stop")
    _ = messenger.call("activate")
    fixture.radio.adapter(.poweredOn, .allowedAlways)
    require(start(generation).error?.code == "invalidHandle" && fixture.radio.startCalls == 0,
            "A delayed native start crossed the stopped generation's fence")
    require(start(generation + 1).error == nil && fixture.radio.startCalls == 1, "The fence blocked a later scan")
    require(stop(generation + 2).error?.code == "invalidHandle" && fixture.radio.stopCalls == 0,
            "An unmatched new stop concealed other active resources")
    let stopped = stop(generation + 1).value as? [String: Any]
    require(stopped?["observerSettled"] as? Bool == true, "The actual scan owner could not stop")
    let next = start(generation + 2)
    fixture.radio.adapter(.poweredOn, .allowedAlways)
    require(next.count == 1 && next.error == nil, "An unmatched busy stop fenced a subsequent scan")

    let prior = fixture.radio
    prior.found(fixture.peer)
    _ = stop(generation + 2)
    let newerFence = stop(generation + 3).value as? [String: Any]
    require(newerFence?["observerSettled"] as? Bool == true,
            "The idle fence did not settle the newer missing start")
    let obsolete = fixture.create(1, ["scanGeneration": generation + 2])
    require((obsolete.value as? [String: Any])?["rejected"] as? String == "invalidHandle"
            && prior.source == nil, "The newer fence allowed arming a peer from the old scan")
    require(prior.peerDiscards == 1, "The newer fence retained the prior radio's peer mapping")
    require(start(generation + 3).error?.code == "invalidHandle", "A delayed start crossed the newer fence")
    let fresh = start(generation + 4)
    fixture.radio.adapter(.poweredOn, .allowedAlways)
    require(fresh.count == 1 && fresh.error == nil && prior.callbacksDisabled && fixture.radio !== prior,
            "The first scan after the newer fence reused a retired callback source")
}

private func connectionRaces() {
    let fixture = Fixture()
    fixture.scan()
    let source = fixture.prepare(100)
    let connect = fixture.forSource("connect", source)
    require(fixture.forSource("cancel", source).value as? String == "pending", "Cancel reported release before callback")
    _ = fixture.forSource("cancel", source)
    require(fixture.radio.cancelCalls == 1, "Cancel was reissued for a pending connect")
    require(fixture.forSource("retire", source).value as? String == "unknown", "Retire released an unsettled connection")
    fixture.radio.connected(source)
    fixture.radio.connected(source)
    require(fixture.radio.cancelCalls == 2 && connect.count == 0, "Late-connect cancellation was not fenced")
    fixture.radio.terminate(source, .connectFailed, .authentication)
    require(connect.error?.code == "authentication", "Terminal connect failure did not settle pending connect")
    require(fixture.messenger.timeline.suffix(2).elementsEqual(["event.terminal", "reply.connect"]),
            "Terminal event did not precede the related connect error")
    let terminal = fixture.messenger.events(of: "terminal").last
    require(terminal?["localRequested"] as? Bool == true && terminal?["release"] as? String == "released",
            "Terminal connection or cancel facts were lost")
    require(fixture.forSource("cancel", source).value as? String == "released", "Cancel missed an already terminal callback")
    require(fixture.forSource("retire", source).value as? String == "released", "Terminal generation did not retire")

    let next = fixture.prepare(101)
    let pending = fixture.forSource("connect", next)
    fixture.radio.terminate(next)
    require(pending.error?.code == "aborted", "Disconnect did not settle pending connect")
    require(fixture.forSource("cancel", next).value as? String == "released", "Late cancel missed the disconnect")
    require(fixture.messenger.events(of: "terminal").last?["localRequested"] as? Bool == false,
            "A late local cancel rewrote remote termination")
    _ = fixture.forSource("retire", next)

    let interrupted = fixture.prepare(102)
    let waiting = fixture.forSource("connect", interrupted)
    _ = fixture.forSource("cancel", interrupted)
    fixture.radio.adapter(.resetting, .unknown)
    fixture.radio.connected(interrupted)
    let beforeRecovery = fixture.radio.cancelCalls
    fixture.radio.adapter(.poweredOn, .allowedAlways)
    fixture.radio.connected(interrupted)
    require(waiting.error?.code == "unavailable" && fixture.radio.cancelCalls == beforeRecovery + 1,
            "A late connect while the adapter reset missed its bounded cancel")
    fixture.radio.terminate(interrupted)
    _ = fixture.forSource("retire", interrupted)

    let fenced = Fixture()
    fenced.scan()
    let absent = MeshchanBleSource(generation: 103, peripheral: fenced.peer)
    require(fenced.forSource("cancel", absent).value as? String == "unknown",
            "Cancel guessed that an undelivered create could not arrive")
    require(fenced.forSource("retire", absent).value as? String == "released",
            "Retire did not fence an absent create generation")
    let lateCreate = fenced.create(absent.generation, token: 1).value as? [String: Any]
    require(lateCreate?["version"] as? Int64 == 1 && lateCreate?["generation"] as? Int64 == absent.generation
            && lateCreate?["rejected"] as? String == "invalidHandle" && fenced.radio.source == nil,
            "A fenced create could still arm a peripheral or lacked scoped rejection proof")
    let prepared = fenced.prepare(104)
    require(fenced.forSource("retire", prepared).value as? String == "unknown",
            "Retire released an armed attempt without a cancel")
    require(fenced.forSource("cancel", prepared).value as? String == "released"
            && fenced.forSource("retire", prepared).value as? String == "released",
            "An armed attempt could not be canceled and retired independently")
}

private func serviceCallbackBetweenRootStopAndCancel() {
    let fixture = Fixture()
    fixture.scan()
    let (source, stop) = fixture.prepareWithStop(109)
    fixture.connect(source)
    let discovery = fixture.forSource("discoverServices", source)
    require(discovery.count == 0, "Service discovery did not wait for the radio")
    let queuedCharacteristics = { fixture.forSource("discoverCharacteristics", source) }

    DispatchQueue.global().sync(execute: stop)
    fixture.radio.serviceDiscovery(source)
    require(discovery.count == 1 && discovery.value == nil && fixture.radio.pendingServices.isEmpty,
            "The in-flight service callback did not settle independently of characteristic discovery")
    let rejected = queuedCharacteristics()
    require(rejected.count == 1 && rejected.error?.code == "dispatchFenced" && fixture.radio.pendingServices.isEmpty,
            "Queued characteristic discovery crossed the root Stop fence")
    require(fixture.radio.cancelCalls == 0 && fixture.messenger.events(of: "terminal").isEmpty,
            "The Stop fence started teardown before Close")

    require(fixture.forSource("cancel", source).value as? String == "pending" && fixture.radio.cancelCalls == 1,
            "Cancel did not preserve ownership until the terminal callback")
    fixture.radio.terminate(source)
    let terminal = fixture.messenger.events(of: "terminal").last
    require(terminal?["localRequested"] as? Bool == true && terminal?["release"] as? String == "released"
            && fixture.forSource("retire", source).value as? String == "released",
            "The locally canceled connection did not release and retire")
}

private func discoverySequencing() {
    let fixture = Fixture()
    fixture.scan()
    let source = fixture.open(110)
    let stale = MeshchanBleSource(generation: source.generation - 1, peripheral: source.peripheral)
    require(fixture.forSource("discoverCharacteristics", source).error?.code == "invalidState",
            "Characteristic discovery was accepted without service discovery")
    let servicesReply = fixture.forSource("discoverServices", source)
    require(servicesReply.count == 0 && fixture.radio.discoverServicesCalls == 1,
            "Service discovery did not reach the radio exactly once")
    require(fixture.forSource("discoverServices", source).error?.code == "busy"
            && fixture.forSource("discoverCharacteristics", source).error?.code == "busy",
            "Pending service discovery did not fence the next discovery request")
    fixture.radio.serviceDiscovery(stale)
    require(servicesReply.count == 0, "A stale service callback completed discovery")
    fixture.radio.serviceDiscovery(source)
    fixture.radio.serviceDiscovery(source, .failure(.authentication))
    fixture.radio.characteristicDiscovery(source, result: .failure(.operationFailed))
    require(servicesReply.count == 1 && servicesReply.value == nil && fixture.radio.pendingServices.isEmpty,
            "Service discovery failed to cache the bindings and settle independently")
    require(fixture.forSource("discoverServices", source).error?.code == "invalidState",
            "Service discovery started again with cached bindings")

    let characteristicsReply = fixture.forSource("discoverCharacteristics", source)
    require(characteristicsReply.count == 0 && fixture.radio.pendingServices == [5],
            "Characteristic discovery did not submit the cached bindings exactly once")
    require(fixture.forSource("discoverCharacteristics", source).error?.code == "busy",
            "Characteristic discovery was accepted while already pending")
    fixture.radio.characteristicDiscovery(stale)
    fixture.radio.characteristicDiscovery(source, service: 99)
    require(characteristicsReply.count == 0, "An unmatched characteristic callback completed discovery")
    fixture.radio.characteristicDiscovery(source)
    fixture.radio.characteristicDiscovery(source)
    let services = characteristicsReply.value as? [[String: Any]]
    let characteristics = services?.first?["characteristics"] as? [[String: Any]]
    require(characteristicsReply.count == 1 && services?.first?["instance"] as? Int64 == 5
            && characteristics?.first?["instance"] as? Int64 == 6,
            "Characteristic discovery lost the result shape or completed more than once")
    require(fixture.forSource("discoverCharacteristics", source).error?.code == "invalidState",
            "Completed characteristic discovery was repeated")
    fixture.radio.terminate(source)
    _ = fixture.forSource("retire", source)

    let interrupted = fixture.open(111)
    require(fixture.forSource("discoverCharacteristics", interrupted).error?.code == "invalidState",
            "Service bindings crossed the attempt boundary")
    _ = fixture.forSource("discoverServices", interrupted)
    fixture.radio.serviceDiscovery(interrupted)
    let interruptedReply = fixture.forSource("discoverCharacteristics", interrupted)
    fixture.radio.terminate(interrupted)
    fixture.radio.characteristicDiscovery(interrupted)
    require(interruptedReply.count == 1 && interruptedReply.error?.code == "aborted"
            && fixture.messenger.events(of: "terminal").last?["localRequested"] as? Bool == false,
            "Remote termination did not settle pending characteristic discovery")
    _ = fixture.forSource("retire", interrupted)

    let empty = fixture.open(112)
    let emptyServices = fixture.forSource("discoverServices", empty)
    fixture.radio.serviceDiscovery(empty, .success([]))
    let submissions = fixture.radio.pendingServices
    let emptyCharacteristics = fixture.forSource("discoverCharacteristics", empty)
    require(emptyServices.count == 1 && emptyServices.value == nil
            && emptyCharacteristics.count == 1 && (emptyCharacteristics.value as? [[String: Any]])?.isEmpty == true
            && fixture.radio.pendingServices == submissions,
            "Successful empty discovery submitted characteristic discovery or failed to settle")
}

private func notificationsAndRebinding() {
    let fixture = Fixture()
    fixture.scan()
    let first = fixture.open(110)
    let old = fixture.gatt(first)
    let enabled = fixture.forGatt("notify", old, ["enabled": true])
    fixture.radio.notifyChanged(old, true)
    require(enabled.value as? Bool == true, "Notify acknowledgment lost the observed enable state")
    fixture.radio.terminate(first)
    _ = fixture.forSource("retire", first)

    let next = fixture.open(111)
    let current = fixture.gatt(next)
    let pending = fixture.forGatt("notify", current, ["enabled": true])
    fixture.radio.received(old, Data([1]), .operationFailed)
    fixture.radio.notifyChanged(current, true)
    require(pending.value as? Bool == true && fixture.messenger.events(of: "notification").isEmpty,
            "A reused binding delivered a retired generation's value")

    // Use mutable no-copy input to exercise the production snapshot and binary codec.
    let valueSize = 32
    let bytes = UnsafeMutablePointer<UInt8>.allocate(capacity: valueSize)
    bytes.initialize(repeating: 83, count: valueSize)
    defer { bytes.deallocate() }
    let value = Data(bytesNoCopy: bytes, count: valueSize, deallocator: .none)
    fixture.radio.received(current, value)
    fixture.radio.received(current, value)
    fixture.radio.received(current, value, .operationFailed)
    bytes[0] = 27
    require(value.first == 27, "The fixture failed to expose a mutable backing buffer")
    fixture.radio.notifyChanged(current, false)
    fixture.radio.received(current, nil, .authentication)

    let notifications = fixture.messenger.events(of: "notification")
    require(notifications.count == 4, "Duplicate or no-value notification was lost")
    require((notifications[0]["bytes"] as? FlutterStandardTypedData)?.data == Data(repeating: 83, count: valueSize),
            "Notification bytes were not copied at enqueue")
    require(notifications[2]["error"] as? String == "operationFailed" && notifications[2]["bytes"] != nil,
            "Notification error with bytes did not reach Dart")
    require(notifications[3]["error"] as? String == "authentication" && notifications[3]["bytes"] == nil,
            "Notification error without bytes was lost after unsolicited notify loss")
    require(fixture.messenger.events(of: "notifyState").last?["notifying"] as? Bool == false,
            "Unsolicited subscription loss was not delivered")

    fixture.radio.terminate(next)
    _ = fixture.forSource("retire", next)
    let third = fixture.open(112)
    let fresh = fixture.gatt(third)
    let initialEnable = fixture.forGatt("notify", fresh, ["enabled": true])
    fixture.radio.notifyChanged(fresh, true)
    require(initialEnable.value as? Bool == true, "Initial enable did not complete")
    fixture.radio.notifying = false
    let enableAgain = fixture.forGatt("notify", fresh, ["enabled": true])
    require(enableAgain.count == 0, "Cached notify state returned a stale success")
    fixture.radio.terminate(third)
    require(enableAgain.error?.code == "aborted", "Terminal callback left notify pending")
    _ = fixture.forSource("retire", third)

    let fourth = fixture.open(113)
    let alreadyNotifying = fixture.gatt(fourth)
    fixture.radio.notifying = true
    let callsBeforeEnable = fixture.radio.notifyCalls
    let confirmed = fixture.forGatt("notify", alreadyNotifying, ["enabled": true])
    require(confirmed.value as? Bool == true && fixture.radio.notifyCalls == callsBeforeEnable,
            "Already-enabled notify did not use the authoritative native state")
    fixture.radio.notifyChanged(alreadyNotifying, false)
    let write = fixture.forGatt("write", alreadyNotifying, [
        "operation": Int64(1), "bytes": FlutterStandardTypedData(bytes: Data([1]))
    ])
    require(write.error?.code == "invalidState" && fixture.radio.submitted.isEmpty
            && fixture.messenger.events(of: "writeSubmission").last?["submission"] as? String == "notSubmitted",
            "An unsolicited disable after the notify fast path left the native write gate open")
}

private func notificationCutoff() {
    var deliveredAfterCutoff: [String] = []
    func check(_ boundary: String, _ cutoff: (Fixture, MeshchanBleGattSource) -> Void) {
        let fixture = Fixture()
        fixture.scan()
        let gatt = fixture.gatt(fixture.open(114))
        let enable = fixture.forGatt("notify", gatt, ["enabled": true])
        fixture.radio.notifyChanged(gatt, true)
        require(enable.value as? Bool == true, "The original subscription did not complete")

        fixture.radio.received(gatt, Data([1]))
        require(fixture.messenger.events(of: "notification").count == 1,
                "The usable subscription did not deliver a successful value")
        cutoff(fixture, gatt)

        let beforeLateValue = fixture.messenger.events(of: "notification").count
        fixture.radio.received(gatt, Data([2]))
        let afterLateValue = fixture.messenger.events(of: "notification").count
        if afterLateValue != beforeLateValue { deliveredAfterCutoff.append(boundary) }

        fixture.radio.received(gatt, nil, .authentication)
        let notifications = fixture.messenger.events(of: "notification")
        require(notifications.count == afterLateValue + 1
                && notifications.last?["error"] as? String == "authentication",
                "A bound native error was lost after \(boundary)")
        fixture.radio.terminate(gatt.connection)
        require(fixture.messenger.events(of: "terminal").last?["release"] as? String == "released"
                && fixture.forSource("retire", gatt.connection).value as? String == "released",
                "Terminal release did not settle after \(boundary)")
    }

    check("notification error") { fixture, gatt in
        fixture.radio.received(gatt, Data([3]), .operationFailed)
        require(fixture.messenger.events(of: "notification").last?["error"] as? String == "operationFailed",
                "The original notification fault was lost")
    }
    check("missing native value") { fixture, gatt in
        fixture.radio.received(gatt, nil)
        require(fixture.messenger.events(of: "notification").last?["error"] as? String == "protocol",
                "A missing native value did not report a protocol error")
    }
    check("unsolicited notification loss") { fixture, gatt in
        fixture.radio.notifying = false
        fixture.radio.received(gatt, Data([3]))
        let loss = fixture.messenger.events(of: "notification").last
        require(loss?["notifying"] as? Bool == false,
                "Unsolicited off-state callback did not reach the owner")
        fixture.radio.notifying = true
    }
    check("unsolicited notification loss without bytes") { fixture, gatt in
        fixture.radio.notifying = false
        fixture.radio.received(gatt, nil)
        let loss = fixture.messenger.events(of: "notification").last
        require(loss?["notifying"] as? Bool == false && loss?["bytes"] == nil && loss?["error"] == nil,
                "The channel replaced an off-state callback without bytes with a protocol error")
        fixture.radio.received(gatt, nil, .authentication)
        let failure = fixture.messenger.events(of: "notification").last
        require(failure?["notifying"] as? Bool == false && failure?["error"] as? String == "authentication",
                "The channel lost the native authentication error from an off-state callback")
        fixture.radio.notifying = true
    }
    check("service invalidation") { fixture, gatt in
        fixture.radio.invalidated(gatt.connection)
        require(fixture.messenger.events(of: "servicesInvalidated").count == 1,
                "Service invalidation did not reach the owner")
    }
    check("local close") { fixture, gatt in
        require(fixture.forSource("cancel", gatt.connection).value as? String == "pending",
                "Local close did not enter the pending release state")
    }
    require(deliveredAfterCutoff.isEmpty, "Successful notifications escaped after: \(deliveredAfterCutoff)")
}

private func localUnsubscribe() {
    for alreadyOff in [false, true] {
        let fixture = Fixture()
        fixture.scan()
        let gatt = fixture.gatt(fixture.open(114))
        let enable = fixture.forGatt("notify", gatt, ["enabled": true])
        fixture.radio.notifyChanged(gatt, true)
        require(enable.value as? Bool == true, "The original subscription did not complete")

        if alreadyOff { fixture.radio.notifying = false }
        let callsBeforeDisable = fixture.radio.notifyCalls
        let disable = fixture.forGatt("notify", gatt, ["enabled": false])
        if !alreadyOff {
            require(disable.count == 0, "Disable completed before its callback")
            fixture.radio.notifying = false
            fixture.radio.received(gatt, Data([4]))
            fixture.radio.received(gatt, nil, .authentication)
            require(disable.count == 0 && fixture.messenger.events(of: "notification").isEmpty,
                    "Off-state callbacks crossed the binding during pending local disable")
            fixture.radio.notifyChanged(gatt, false)
        }
        require(disable.value as? Bool == false
                && fixture.radio.notifyCalls == callsBeforeDisable + (alreadyOff ? 0 : 1),
                "The local disable did not confirm the actual notify state")

        fixture.radio.received(gatt, nil, .authentication)
        require(fixture.messenger.events(of: "notification").isEmpty,
                "A late error from a locally disabled subscription reached the owner")
        let bytes = FlutterStandardTypedData(bytes: Data([1]))
        let write = fixture.forGatt("write", gatt, ["operation": Int64(1), "bytes": bytes])
        require(write.count == 0 && fixture.radio.submitted == [Data([1])],
                "A retired subscription blocked native writes")
        fixture.radio.wrote(gatt)
        require(write.count == 1 && write.error == nil, "The native write did not settle")

        let resubscribe = fixture.forGatt("notify", gatt, ["enabled": true])
        fixture.radio.received(gatt, nil, .authentication)
        require(resubscribe.count == 0 && fixture.messenger.events(of: "notification").isEmpty,
                "A late error crossed the retired binding during pending re-enable")

        fixture.radio.notifying = true
        fixture.radio.received(gatt, Data([2]))
        let early = fixture.messenger.events(of: "notification")
        require(resubscribe.count == 0 && early.count == 1
                && (early.first?["bytes"] as? FlutterStandardTypedData)?.data == Data([2]),
                "An already-notifying value was lost before enable confirmation")

        fixture.radio.notifyChanged(gatt, true)
        fixture.radio.received(gatt, Data([3]))
        require(resubscribe.value as? Bool == true && fixture.messenger.events(of: "notification").count == 2,
                "An explicit resubscribe did not restore notification delivery")
        let resumedWrite = fixture.forGatt("write", gatt, ["operation": Int64(2), "bytes": bytes])
        require(resumedWrite.count == 0 && fixture.radio.submitted == [Data([1]), Data([1])],
                "The old callback poisoned writes after re-enable")
        fixture.radio.wrote(gatt)
        require(resumedWrite.count == 1 && resumedWrite.error == nil, "The resumed write did not settle")
    }
}

private func writeAndFaults() {
    let fixture = Fixture()
    fixture.scan()
    let connected = fixture.open(120)
    let gatt = fixture.gatt(connected)
    require(fixture.forSource("maximum", connected, ["writeType": "withResponse"]).value as? Int == 190,
            "With-response maximum did not use the requested type")
    require(fixture.forSource("maximum", connected, ["writeType": "withoutResponse"]).value as? Int == 20,
            "Without-response maximum did not use the requested type")

    let bytes = FlutterStandardTypedData(bytes: Data([31, 32, 33]))
    fixture.radio.acceptWrite = false
    func write(_ operation: Int) -> Reply { fixture.forGatt("write", gatt, ["operation": operation, "bytes": bytes]) }
    require(write(1).error?.code == "invalidHandle", "Radio refused the write but reply succeeded")
    fixture.radio.acceptWrite = true
    let submitted = write(2)
    require(submitted.count == 0, "The native boundary was mistaken for write completion")
    require(write(3).error?.code == "busy", "A second write entered the pending platform write")
    let notify = fixture.forGatt("notify", gatt, ["enabled": true])
    fixture.radio.invalidated(connected)
    require(submitted.error?.code == "aborted" && notify.error?.code == "aborted",
            "Service invalidation left an operation pending")
    require(fixture.messenger.timeline.suffix(3).elementsEqual(
        ["event.servicesInvalidated", "reply.notify", "reply.write"]), "Service invalidation ordering was lost")
    require(fixture.forSource("retire", connected).value as? String == "unknown", "Service invalidation implied release")
    require(fixture.forSource("cancel", connected).value as? String == "pending", "Platform cancel implied release")
    require(write(4).error?.code == "invalidState", "Closing did not fence the next write")
    fixture.radio.terminate(connected)
    _ = fixture.forSource("retire", connected)
    require(write(5).error?.code == "invalidHandle", "Retire reopened the native write gate")
    require(write(5).error?.code == "invalidHandle", "Duplicate operation ID was accepted")
    let facts = fixture.messenger.events(of: "writeSubmission").compactMap { $0["submission"] as? String }
    require(facts == ["notSubmitted", "submitted", "notSubmitted", "notSubmitted", "notSubmitted"],
            "Native write facts lost outcome or changed after cleanup")
    require(fixture.radio.submitted == [Data([31, 32, 33])], "Unexpected native write count or bytes")

    let next = fixture.open(121)
    let discovery = fixture.forSource("discoverServices", next)
    fixture.radio.adapter(.unauthorized, .denied)
    require(discovery.error?.code == "aborted", "Adapter loss left discovery pending")
    let terminal = fixture.messenger.events(of: "terminal").last
    require(terminal?["reason"] as? String == "adapterLost" && terminal?["release"] as? String == "unknown",
            "Adapter loss incorrectly released native ownership")
    require(fixture.forSource("cancel", next).value as? String == "unknown", "Missing terminal observation was hidden")
    fixture.radio.terminate(next)
    require(fixture.forSource("retire", next).value as? String == "released", "Late terminal callback was lost")
}

private func actualWriteReplies() {
    let fixture = Fixture()
    fixture.scan()
    let source = fixture.open(130)
    let gatt = fixture.gatt(source)
    let firstID = Int64(1) << 38
    let bytes = FlutterStandardTypedData(bytes: Data([34, 29]))
    let success = fixture.forGatt("write", gatt, ["operation": firstID, "bytes": bytes])
    let submitted = fixture.messenger.events(of: "writeSubmission").last
    require(submitted?["operation"] as? Int64 == firstID && submitted?["submission"] as? String == "submitted",
            "Submission did not report the correlated 64-bit write identity")
    require(success.count == 0, "Submission settled write before native response")
    fixture.radio.wrote(gatt)
    require(success.count == 1 && success.error == nil, "Successful native write callback did not settle")
    let failed = fixture.forGatt("write", gatt, ["operation": firstID + 1, "bytes": bytes])
    fixture.radio.wrote(gatt, .authentication)
    require(failed.count == 1 && failed.error?.code == "authentication", "Actual native write error was lost")
    fixture.radio.wrote(gatt)
    require(failed.count == 1, "An unmatched native write response settled twice")
}

private func writeEvidenceCutoff() {
    let bytes = FlutterStandardTypedData(bytes: Data([0x16, 3]))
    for lateBy in [-1, 0, 1] {
        let fixture = Fixture()
        fixture.scan()
        let source = fixture.open(140)
        let gatt = fixture.gatt(source)
        let cutoff = fixture.nowMicros + 1_000
        let fields = ["operation": 1, "bytes": bytes, "evidenceCutoffMicros": cutoff] as [String: Any]
        var malformed = fields
        malformed["evidenceCutoffMicros"] = true
        require(fixture.forGatt("write", gatt, malformed).error?.code == "protocol",
                "A malformed evidence cutoff entered the write gate")
        fixture.nowMicros = cutoff + Int64(lateBy)
        let reply = fixture.forGatt("write", gatt, fields)
        let fact = fixture.messenger.events(of: "writeSubmission").last
        require(fact?["operation"] as? Int64 == 1, "Native evidence lost the write identity")
        if lateBy < 0 {
            require(fact?["submission"] as? String == "submitted" && fixture.radio.submitted.count == 1,
                    "Evidence before the cutoff did not allow submission")
            fixture.radio.wrote(gatt)
            require(reply.count == 1 && reply.error == nil, "The timely write did not settle")
        } else {
            require(reply.count == 1 && reply.error?.code == "evidenceExpired",
                    "The native write at or after expired evidence was accepted")
            require(fact?["submission"] as? String == "notSubmitted" && fixture.radio.submitted.isEmpty,
                    "The native rejection did not prove the absence of a CoreBluetooth write")
        }
    }
}

private func writeSessionCutoff() {
    let bytes = FlutterStandardTypedData(bytes: Data([0x16, 3]))
    for (lateBy, firstWrite) in [(-1, false), (0, false), (1, false), (0, true)] {
        let fixture = Fixture()
        fixture.scan()
        let gatt = fixture.gatt(fixture.open(141))
        let cutoff = fixture.nowMicros + 1_000
        if !firstWrite {
            let first = fixture.forGatt("write", gatt, ["operation": 1, "bytes": bytes, "writeCutoffMicros": cutoff])
            fixture.radio.wrote(gatt)
            require(first.count == 1 && first.error == nil, "The first write did not settle")
        }
        let operation: Int64 = firstWrite ? 1 : 2
        let previousCount = fixture.radio.submitted.count
        var fields = ["operation": operation, "bytes": bytes, "writeCutoffMicros": cutoff] as [String: Any]
        if firstWrite { fields["evidenceCutoffMicros"] = cutoff }

        fixture.nowMicros = cutoff + Int64(lateBy)
        let reply = fixture.forGatt("write", gatt, fields)
        let fact = fixture.messenger.events(of: "writeSubmission").last
        require(fact?["operation"] as? Int64 == operation, "The write deadline lost the native operation identity")
        if lateBy < 0 {
            require(fact?["submission"] as? String == "submitted" && fixture.radio.submitted.count == previousCount + 1,
                    "A timely later write did not reach CoreBluetooth")
            fixture.radio.wrote(gatt)
            require(reply.count == 1 && reply.error == nil, "The timely later write did not settle")
        } else {
            require(reply.count == 1 && reply.error?.code == "writeDeadlineExpired",
                    "A write at or after the Session cutoff was not rejected with the typed timeout")
            require(fact?["submission"] as? String == "notSubmitted" && fixture.radio.submitted.count == previousCount,
                    "The deadline rejection did not prove the absence of a CoreBluetooth write")
        }
    }
}

private func openPreparationCutoffs() {
    for (field, error) in [("evidenceCutoffMicros", "evidenceExpired"),
                           ("initializationCutoffMicros", "initializationDeadlineExpired")] {
        for step in ["connect", "createConnection", "services", "characteristics", "secondCharacteristic", "maximum", "notify"] {
            let fixture = Fixture()
            fixture.scan()
            let cutoff = fixture.nowMicros + 1_000
            let source = MeshchanBleSource(generation: 142, peripheral: fixture.peer)
            if step == "createConnection" { fixture.nowMicros = cutoff }
            let create = fixture.create(source.generation, [field: cutoff])
            if step == "createConnection" {
                require((create.value as? [String: Any])?["rejected"] as? String == error
                        && fixture.radio.source == nil, "Expired create armed a native connection")
                continue
            }
            require(create.count == 1 && (create.value as? [String: Any])?["dispatchToken"] is Int64,
                    "Timely create was not admitted")
            if step == "connect" { fixture.nowMicros = cutoff }
            let connect = fixture.forSource("connect", source)
            if step == "connect" {
                require(connect.count == 1 && connect.error?.code == error && fixture.radio.connectCalls == 0,
                        "Expired connect entered CoreBluetooth")
                require(fixture.forSource("cancel", source).value as? String == "released"
                        && fixture.radio.cancelCalls == 0, "Rejected connect did not remain prepared for cleanup")
                continue
            }
            require(connect.count == 0 && fixture.radio.connectCalls == 1, "Timely connect did not reach the radio")
            fixture.radio.connected(source)

            if step == "services" { fixture.nowMicros = cutoff }
            let services = fixture.forSource("discoverServices", source)
            if step == "services" {
                require(services.count == 1 && services.error?.code == error && fixture.radio.discoverServicesCalls == 0,
                        "Expired service discovery entered CoreBluetooth")
                continue
            }
            require(services.count == 0 && fixture.radio.discoverServicesCalls == 1,
                    "Timely service discovery did not wait for the radio")
            if step == "characteristics" { fixture.nowMicros = cutoff }
            if step == "secondCharacteristic" {
                fixture.radio.onDiscoverCharacteristics = { [weak fixture] in fixture?.nowMicros = cutoff }
                fixture.radio.serviceDiscovery(source, .success([
                    MeshchanBleGattService(instance: 5, uuid: "180F"),
                    MeshchanBleGattService(instance: 7, uuid: "180A"),
                ]))
            } else {
                fixture.radio.serviceDiscovery(source)
            }
            require(services.count == 1 && services.value == nil && fixture.radio.pendingServices.isEmpty,
                    "A service callback did not settle independently of characteristic discovery")

            let characteristics = fixture.forSource("discoverCharacteristics", source)
            if step == "characteristics" {
                require(characteristics.count == 1 && characteristics.error?.code == error
                        && fixture.radio.pendingServices.isEmpty, "Expired characteristic discovery entered CoreBluetooth")
                continue
            }
            if step == "secondCharacteristic" {
                fixture.radio.characteristicDiscovery(source)
                require(characteristics.count == 1 && characteristics.error?.code == error
                        && fixture.radio.pendingServices == [5], "Expiry between services did not stop the next submission")
                continue
            }
            fixture.radio.characteristicDiscovery(source)
            require(characteristics.count == 1 && characteristics.error == nil,
                    "Timely characteristic discovery did not settle")

            fixture.nowMicros = cutoff
            if step == "maximum" {
                let maximum = fixture.forSource("maximum", source, ["writeType": "withResponse"])
                require(maximum.error?.code == error, "An expired maximum-length query was accepted")
            } else {
                let gatt = MeshchanBleGattSource(connection: source, service: 5, characteristic: 6)
                let enable = fixture.forGatt("notify", gatt, ["enabled": true])
                require(enable.count == 1 && enable.error?.code == error && fixture.radio.notifyCalls == 0,
                        "Expired notification enable entered CoreBluetooth")
                fixture.radio.notifying = true
                let disable = fixture.forGatt("notify", gatt, ["enabled": false])
                require(disable.count == 0 && fixture.radio.notifyCalls == 1,
                        "Expired Open cutoffs prevented notification cleanup")
                fixture.radio.notifyChanged(gatt, false)
                require(disable.count == 1 && disable.error == nil, "Notification cleanup did not settle")
            }
        }
    }
}

private func stopFencesQueuedPlatformCreate() {
    let fixture = Fixture()
    fixture.scan()
    let generation: Int64 = 147
    let reservation = fixture.reserve(generation)
    let source = MeshchanBleSource(generation: generation, peripheral: fixture.peer)
    let queuedCreate = fixture.messenger.queue(
        "createConnection", fixture.createArguments(generation, token: reservation.token)
    )
    require(fixture.radio.armCalls == 0 && fixture.radio.source == nil,
            "Reserving a dispatch fence armed the radio")

    DispatchQueue.global().sync(execute: reservation.stop)
    let rejected = queuedCreate()
    let fields = rejected.value as? [String: Any]
    require(rejected.count == 1 && fields?["version"] as? Int64 == 1
            && fields?["generation"] as? Int64 == generation && fields?["rejected"] as? String == "dispatchFenced"
            && fields?["dispatchToken"] == nil && fields?["fenceDispatchAddress"] == nil,
            "A fenced create did not return scoped proof of rejection")
    require(fixture.radio.armCalls == 0 && fixture.radio.source == nil
            && fixture.radio.connectCalls == 0 && fixture.radio.cancelCalls == 0
            && fixture.messenger.events(of: "terminal").isEmpty,
            "Queued create crossed Stop or triggered teardown")
    let nextReservation = fixture.reserve(generation + 1)
    require(fixture.forSource("cancel", source).value as? String == "unknown"
            && fixture.forSource("retire", source).value as? String == "released",
            "A fenced create appeared to own the radio")
    require(fixture.reserve(generation + 1) == nextReservation,
            "Retiring a rejected create discarded the later reservation")
    let next = fixture.prepare(generation + 1)
    require(fixture.radio.armCalls == 1 && fixture.radio.source == next,
            "A rejected create kept the reservation or stopped the next generation")
}

private func retireUnusedDispatchReservation() {
    let fixture = Fixture()
    let messenger = fixture.messenger
    let generation: Int64 = 148
    let generationFields: [String: Any] = ["generation": generation]
    var deliverReply: (() -> Void)?
    let reserve = messenger.queue("reserveDispatchFence", generationFields) { deliverReply = $0 }()
    let retry = messenger.queue("reserveDispatchFence", generationFields)
    require(reserve.count == 0 && deliverReply != nil && fixture.radios.isEmpty,
            "A reservation allocated a radio or completed the withheld reply")
    require(messenger.call("reserveDispatchFence", ["generation": generation + 1]).error?.code == "busy",
            "An unused reservation was replaced by a different generation")
    require(messenger.call("retire", generationFields).value as? String == "released"
            && fixture.radios.isEmpty, "A matching retire did not settle the passive reservation")
    require(retry().error?.code == "invalidHandle", "A delayed reserve reopened a retired generation")

    deliverReply?()
    let retired = DispatchReceipt(reserve, generation: generation)
    let nextGeneration = generation + 1
    let next = fixture.reserve(nextGeneration)
    require(next.token != retired.token && fixture.reserve(nextGeneration) == next && fixture.radios.isEmpty,
            "The next generation inherited a retired token or allocated multiple fences")
    fixture.scan()

    let late = fixture.create(generation, token: retired.token).value as? [String: Any]
    require(late?["rejected"] as? String == "invalidHandle" && fixture.radio.armCalls == 0,
            "A retired reservation admitted a late create")
    require(fixture.create(nextGeneration, token: retired.token).error?.code == "invalidHandle"
            && fixture.reserve(nextGeneration) == next && fixture.radio.armCalls == 0,
            "A mismatched token took or erased a different reservation")
    retired.stop()
    let accepted = DispatchReceipt(fixture.create(nextGeneration, token: next.token), generation: nextGeneration)
    let replayed = DispatchReceipt(fixture.create(nextGeneration, token: next.token), generation: nextGeneration)
    require(accepted == next && replayed == next && fixture.radio.armCalls == 1,
            "A retired Stop affected the next reservation or a duplicate create rearmed its peer")
    require(fixture.create(nextGeneration, token: retired.token).error?.code == "invalidHandle"
            && fixture.radio.armCalls == 1 && fixture.radio.source?.generation == nextGeneration,
            "A conflicting create disturbed the owner or claimed the generation had no owner")
}

private func stopFencesQueuedPlatformPreparation() {
    for method in ["connect", "discoverServices"] {
        let fixture = Fixture()
        fixture.scan()
        let (source, stop) = fixture.prepareWithStop(145)
        let connected = method == "discoverServices"
        if connected { fixture.connect(source) }
        let queuedRequest = { fixture.forSource(method, source) }

        DispatchQueue.global().sync(execute: stop)
        let rejected = queuedRequest()
        require(rejected.count == 1 && rejected.error?.code == "dispatchFenced"
                && fixture.radio.connectCalls == (connected ? 1 : 0) && fixture.radio.discoverServicesCalls == 0,
                "Queued \(method) crossed the root Stop fence")
        require(fixture.radio.source == source && fixture.radio.cancelCalls == 0
                && fixture.messenger.events(of: "terminal").isEmpty,
                "Fencing \(method) started teardown before Close")

        let cancel = fixture.forSource("cancel", source)
        if connected {
            require(cancel.value as? String == "pending" && fixture.radio.cancelCalls == 1,
                    "Close could not cancel the fenced connection")
            fixture.radio.terminate(source)
        } else {
            require(cancel.value as? String == "released" && fixture.radio.cancelCalls == 0,
                    "Close could not release the fenced prepared attempt")
        }
        require(fixture.forSource("retire", source).value as? String == "released",
                "Close could not retire the fenced attempt")
    }

    let fixture = Fixture()
    fixture.scan()
    let (source, stop) = fixture.prepareWithStop(146)
    fixture.connect(source)
    let gatt = fixture.gatt(source)
    let queuedMaximum = { fixture.forSource("maximum", source, ["writeType": "withResponse"]) }
    let queuedEnable = { fixture.forGatt("notify", gatt, ["enabled": true]) }

    DispatchQueue.global().sync(execute: stop)
    let maximum = queuedMaximum()
    require(maximum.count == 1 && maximum.error?.code == "dispatchFenced" && fixture.radio.maximumCalls == 0,
            "A queued maximum-length query crossed the root Stop fence")
    let enable = queuedEnable()
    require(enable.count == 1 && enable.error?.code == "dispatchFenced" && fixture.radio.notifyCalls == 0,
            "Queued notification enable crossed the root Stop fence")
    fixture.radio.notifying = true
    let duplicateEnable = queuedEnable()
    require(duplicateEnable.count == 1 && duplicateEnable.error?.code == "dispatchFenced",
            "A queued idempotent enable could bind notifications after Stop")
    require(fixture.radio.cancelCalls == 0 && fixture.messenger.events(of: "terminal").isEmpty,
            "Fencing GATT preparation started teardown before Close")

    let disable = fixture.forGatt("notify", gatt, ["enabled": false])
    require(disable.count == 0 && fixture.radio.notifyCalls == 1,
            "Fencing notification enable prevented notification disable")
    fixture.radio.notifyChanged(gatt, false)
    require(disable.count == 1 && disable.value as? Bool == false, "Notification disable did not settle")
    require(fixture.forSource("cancel", source).value as? String == "pending" && fixture.radio.cancelCalls == 1,
            "Close could not cancel the fenced GATT attempt")
    fixture.radio.terminate(source)
    require(fixture.forSource("retire", source).value as? String == "released",
            "Close could not retire the fenced GATT attempt")
}

private func stopFencesQueuedPlatformWrite() {
    let fixture = Fixture()
    fixture.scan()
    let (source, stop) = fixture.prepareWithStop(143)
    fixture.connect(source)
    let gatt = fixture.gatt(source)
    let bytes = FlutterStandardTypedData(bytes: Data([0x16, 3]))
    let queuedWrite = { fixture.forGatt("write", gatt, ["operation": 1, "bytes": bytes]) }

    // The write is ready for platform delivery. The root applies Stop before
    // that delivery and the worker has yet to send Close.
    DispatchQueue.global().sync(execute: stop)
    let rejected = queuedWrite()
    let submission = fixture.messenger.events(of: "writeSubmission").last
    require(rejected.error?.code == "dispatchFenced" && fixture.radio.submitted.isEmpty && fixture.radio.maximumCalls == 0
            && submission?["operation"] as? Int64 == 1 && submission?["submission"] as? String == "notSubmitted",
            "A queued platform write crossed the root Stop fence")
    require(fixture.radio.cancelCalls == 0 && fixture.messenger.events(of: "terminal").isEmpty,
            "The Stop fence started teardown before Close")
    _ = fixture.forSource("cancel", source)
    fixture.radio.terminate(source)
    require(fixture.forSource("retire", source).value as? String == "released", "Close did not release the fenced attempt")

    let next = fixture.gatt(fixture.open(144))
    stop()
    let writing = fixture.forGatt("write", next, ["operation": 1, "bytes": bytes])
    fixture.radio.wrote(next)
    require(writing.count == 1 && writing.error == nil && fixture.radio.submitted.count == 1,
            "A retired Stop token fenced the next connection")
}

private func safeNativeError() {
    let privateDetails = "fixture-hidden-name fixture-pin 5FFC5798-5FEA-47F0-A9F6-E1B0555D4685 [87, 19]"
    let error = NSError(domain: CBATTErrorDomain, code: CBATTError.Code.insufficientAuthentication.rawValue,
                        userInfo: [NSLocalizedDescriptionKey: privateDetails, "private": privateDetails])
    require(MeshchanBleFailure.project(error) == .authentication, "Meaningful native authentication category was lost")
    let peerDenial = NSError(domain: CBATTErrorDomain, code: CBATTError.Code.insufficientAuthorization.rawValue,
                             userInfo: [NSLocalizedDescriptionKey: privateDetails])
    let projectedDenial = MeshchanBleFailure.project(peerDenial)
    require(projectedDenial == .peerAuthorization,
            "The native mapper lost the peer authorization category")
    let fixture = Fixture()
    fixture.scan()
    let gatt = fixture.gatt(fixture.open(145))
    let enable = fixture.forGatt("notify", gatt, ["enabled": true])
    fixture.radio.notifyChanged(gatt, false, projectedDenial)
    let state = fixture.messenger.events(of: "notifyState").last
    require(state?["error"] as? String == "peerAuthorization" && enable.error?.code == "peerAuthorization"
            && enable.error?.message == nil && enable.error?.details == nil,
            "The channel lost the safe peer authorization reason")
    fixture.radio.terminate(gatt.connection)
    _ = fixture.forSource("retire", gatt.connection)

    let unknown = NSError(domain: privateDetails, code: 91, userInfo: [NSLocalizedDescriptionKey: privateDetails])
    require(MeshchanBleFailure.project(unknown)?.rawValue == "operationFailed", "Unsafe native error was forwarded")
}

@main
private enum Main {
    static func main() {
        passiveAndScan()
        boundedCandidates()
        scanGenerationFence()
        connectionRaces()
        serviceCallbackBetweenRootStopAndCancel()
        discoverySequencing()
        notificationsAndRebinding()
        notificationCutoff()
        localUnsubscribe()
        writeAndFaults()
        actualWriteReplies()
        writeEvidenceCutoff()
        writeSessionCutoff()
        openPreparationCutoffs()
        stopFencesQueuedPlatformCreate()
        retireUnusedDispatchReservation()
        stopFencesQueuedPlatformPreparation()
        stopFencesQueuedPlatformWrite()
        safeNativeError()
        print("PASS: 19 Darwin BLE state and StandardMethodCodec groups")
    }
}
