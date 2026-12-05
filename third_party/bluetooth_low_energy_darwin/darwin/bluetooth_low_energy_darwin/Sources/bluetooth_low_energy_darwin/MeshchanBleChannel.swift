import CoreFoundation
import Foundation

#if os(iOS)
import Flutter
#elseif os(macOS)
import FlutterMacOS
#endif

// StandardMethodCodec schema version 1. The application validates every result
// and event independently. The upstream Pigeon schema and generated files are
// retained unchanged.
final class MeshchanBleChannel {
    private static let version: Int64 = 1
    private let channel: FlutterMethodChannel
    private let nowMicros: () -> Int64
    private let makeRadio: (MeshchanBleState) -> MeshchanBleRadio
    private var sequence = Int64(0)
    private lazy var state = MeshchanBleState(
        makeRadio: makeRadio,
        nowMicros: nowMicros,
        emit: { [weak self] in self?.send($0) }
    )

    init(_ messenger: FlutterBinaryMessenger,
         // Match the Dart VM's Darwin Timeline.now clock and microsecond units.
         nowMicros: @escaping () -> Int64 = { Int64(clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW) / 1_000) },
         makeRadio: @escaping (MeshchanBleState) -> MeshchanBleRadio = { MeshchanBleCoreBluetooth(owner: $0) }) {
        self.makeRadio = makeRadio
        self.nowMicros = nowMicros
        channel = FlutterMethodChannel(name: "meshchan/ble_backend", binaryMessenger: messenger)
        channel.setMethodCallHandler { [weak self] call, reply in
            guard let self else { return reply(Self.error(.unavailable)) }
            self.handle(call, reply)
        }
    }

    func detach() {
        state.detach()
        channel.setMethodCallHandler(nil)
    }

    private func handle(_ call: FlutterMethodCall, _ reply: @escaping FlutterResult) {
        guard let fields = call.arguments as? [String: Any],
              Self.integer(fields["version"]) == Self.version else {
            return reply(Self.error(.protocolError))
        }
        let args = Arguments(fields)
        do {
            switch call.method {
            case "snapshot":
                reply(snapshot())
            case "activate":
                state.activate()
                reply(snapshot())
            case "scanStart":
                try state.scanStart(args.id("generation"), services: args.services()) {
                    Self.finish($0, reply) { _ in nil }
                }
            case "scanStop":
                try Self.finish(state.scanStop(args.id("generation")), reply, Self.scanStopFields)
            case "reserveDispatchFence":
                let generation = try args.id("generation")
                Self.finish(state.reserveDispatchFence(generation), reply) { token in
                    Self.dispatchFenceFields(generation, token: token)
                }
            case "createConnection":
                let generation = try args.id("generation")
                switch try state.createConnection(
                    generation, scanGeneration: args.id("scanGeneration"),
                    peripheral: args.id("peripheral"),
                    dispatchToken: args.id("dispatchToken"),
                    cutoffs: MeshchanBleOpenCutoffs(
                        initializationMicros: args.optionalPositiveInteger("initializationCutoffMicros"),
                        evidenceMicros: args.optionalPositiveInteger("evidenceCutoffMicros")
                    )
                ) {
                case .success(let token):
                    reply(Self.dispatchFenceFields(generation, token: token))
                case .failure(let failure):
                    // This proof comes only from the native admission gate.
                    reply(["version": Self.version, "generation": generation, "rejected": failure.rawValue])
                }
            case "connect":
                try state.connect(args.id("generation")) { Self.finish($0, reply) { _ in nil } }
            case "cancel":
                try reply(state.cancel(args.id("generation")).rawValue)
            case "retire":
                try reply(state.retire(args.id("generation")).rawValue)
            case "discoverServices":
                try state.discoverServices(args.id("generation")) { Self.finish($0, reply) { _ in nil } }
            case "discoverCharacteristics":
                try state.discoverCharacteristics(args.id("generation")) {
                    Self.finish($0, reply) { $0.map(Self.serviceFields) }
                }
            case "notify":
                try state.notify(
                    args.id("generation"), service: args.id("service"),
                    characteristic: args.id("characteristic"), enabled: args.bool("enabled")
                ) { Self.finish($0, reply) { $0 } }
            case "maximum":
                try Self.finish(
                    state.maximum(args.id("generation"), withResponse: args.withResponse()), reply
                ) { $0 }
            case "write":
                try state.write(
                    args.id("generation"), service: args.id("service"), characteristic: args.id("characteristic"),
                    operation: args.id("operation"), value: args.bytes(),
                    writeCutoffMicros: args.optionalPositiveInteger("writeCutoffMicros"),
                    evidenceCutoffMicros: args.optionalPositiveInteger("evidenceCutoffMicros")
                ) {
                    Self.finish($0, reply) { _ in nil }
                }
            default:
                reply(FlutterMethodNotImplemented)
            }
        } catch let failure as MeshchanBleFailure {
            reply(Self.error(failure))
        } catch {
            reply(Self.error(.protocolError))
        }
    }

    private func snapshot() -> [String: Any] {
        [
            "version": Self.version,
            "state": state.adapterState.rawValue,
            "authorization": state.authorization.rawValue,
            "centralAllocations": MeshchanBleAllocations.central,
            "peripheralAllocations": MeshchanBleAllocations.peripheral,
        ]
    }

    private func send(_ event: MeshchanBleEvent) {
        var fields: [String: Any]
        switch event {
        case .adapter(let state, let authorization):
            fields = ["type": "adapter", "state": state.rawValue, "authorization": authorization.rawValue]
        case .discovery(let generation, let peer):
            fields = ["type": "discovery", "generation": generation, "peripheral": peer.instance]
            fields["name"] = peer.name
            fields["rssi"] = peer.rssi
            fields["peerIdentity"] = peer.identity?.uuidString
        case .scanStopped(let generation, let result):
            fields = Self.scanStopFields(result)
            fields["type"] = "scanStopped"
            fields["generation"] = generation
        case .connected(let source):
            fields = Self.connectionFields(source, type: "connected")
        case .terminal(let source, let reason, let localRequested, let release, let error):
            fields = Self.connectionFields(source, type: "terminal")
            fields["reason"] = reason.rawValue
            fields["localRequested"] = localRequested
            fields["release"] = release.rawValue
            fields["error"] = error?.rawValue
        case .notifyState(let source, let notifying, let error):
            fields = Self.notificationFields(source, type: "notifyState", notifying: notifying, error: error)
        case .notification(let source, let notifying, let bytes, let error):
            fields = Self.notificationFields(source, type: "notification", notifying: notifying, error: error)
            fields["bytes"] = bytes.map { FlutterStandardTypedData(bytes: $0) }
        case .servicesInvalidated(let source, let services):
            fields = Self.connectionFields(source, type: "servicesInvalidated")
            fields["services"] = services
        case .writeSubmission(let source, let operation, let submission):
            fields = Self.connectionFields(source, type: "writeSubmission")
            fields["operation"] = operation
            fields["submission"] = submission.rawValue
        }
        sequence += 1
        fields["version"] = Self.version
        fields["sequence"] = sequence
        channel.invokeMethod("event", arguments: fields)
    }

    private static func connectionFields(_ source: MeshchanBleSource, type: String) -> [String: Any] {
        ["type": type, "generation": source.generation, "peripheral": source.peripheral]
    }

    private static func notificationFields(_ source: MeshchanBleGattSource, type: String, notifying: Bool,
                                           error: MeshchanBleFailure?) -> [String: Any] {
        var fields = connectionFields(source.connection, type: type)
        fields["service"] = source.service
        fields["characteristic"] = source.characteristic
        fields["notifying"] = notifying
        fields["error"] = error?.rawValue
        return fields
    }

    private static func scanStopFields(_ result: MeshchanBleScanStop) -> [String: Any] {
        ["stopped": result.stopped, "observerSettled": result.observerSettled]
    }

    private static func dispatchFenceFields(_ generation: Int64, token: Int64) -> [String: Any] {
        ["version": version, "generation": generation, "dispatchToken": token,
         "fenceDispatchAddress": MeshchanBleDispatchFence.stopAddress]
    }

    private static func serviceFields(_ service: MeshchanBleGattService) -> [String: Any] {
        ["instance": service.instance, "uuid": service.uuid, "characteristics": service.characteristics.map {
            ["instance": $0.instance, "uuid": $0.uuid, "properties": Int64($0.properties), "notifying": $0.notifying]
        }]
    }

    private static func finish<T>(_ result: Result<T, MeshchanBleFailure>, _ reply: FlutterResult,
                                  _ encode: (T) -> Any?) {
        switch result {
        case .success(let value): reply(encode(value))
        case .failure(let failure): reply(error(failure))
        }
    }

    private static func error(_ failure: MeshchanBleFailure) -> FlutterError {
        FlutterError(code: failure.rawValue, message: nil, details: nil)
    }

    private static func integer(_ value: Any?) -> Int64? {
        guard let number = value as? NSNumber, CFGetTypeID(number) == CFNumberGetTypeID() else { return nil }
        let representation = String(cString: number.objCType)
        guard representation != "d", representation != "f" else { return nil }
        return number.int64Value
    }

    private struct Arguments {
        let fields: [String: Any]

        init(_ fields: [String: Any]) {
            self.fields = fields
        }

        func id(_ key: String) throws -> Int64 {
            guard let value = MeshchanBleChannel.integer(fields[key]), value > 0 else {
                throw MeshchanBleFailure.protocolError
            }
            return value
        }

        func optionalPositiveInteger(_ key: String) throws -> Int64? {
            guard fields[key] != nil else { return nil }
            return try id(key)
        }

        func bool(_ key: String) throws -> Bool {
            guard let value = fields[key] as? NSNumber, CFGetTypeID(value) == CFBooleanGetTypeID() else {
                throw MeshchanBleFailure.protocolError
            }
            return value.boolValue
        }

        func services() throws -> [String] {
            guard let identifiers = fields["services"] as? [String],
                  identifiers.allSatisfy(Self.isBluetoothUUID) else { throw MeshchanBleFailure.protocolError }
            return identifiers
        }

        func withResponse() throws -> Bool {
            switch fields["writeType"] as? String {
            case "withResponse": return true
            case "withoutResponse": return false
            default: throw MeshchanBleFailure.protocolError
            }
        }

        func bytes() throws -> Data {
            guard let typed = fields["bytes"] as? FlutterStandardTypedData, typed.type == .uInt8 else {
                throw MeshchanBleFailure.protocolError
            }
            return typed.data.withUnsafeBytes { Data($0) }
        }

        private static func isBluetoothUUID(_ text: String) -> Bool {
            if UUID(uuidString: text) != nil { return true }
            let bytes = text.utf8
            return (bytes.count == 4 || bytes.count == 8) &&
                bytes.allSatisfy { (48...57).contains($0) || (65...70).contains($0) || (97...102).contains($0) }
        }
    }
}
