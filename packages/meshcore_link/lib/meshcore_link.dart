/// Reusable, Flutter-independent communication core for MeshCore applications.
///
/// Serial diagnostics do not identify devices or establish protocol sessions.
library;

export 'src/connection_target.dart'
    show
        CompanionTransportKind,
        ConnectionTarget,
        UsbSerialTarget,
        TcpTarget,
        BleTarget;
export 'src/diagnostics/diagnostic_results.dart'
    show
        DiagnosticTaskReason,
        DiagnosticTaskStage,
        DiagnosticListenStopReason,
        DiagnosticCleanupState,
        DiagnosticTaskStartError,
        DiagnosticTaskFailure,
        DiagnosticSendFacts,
        DiagnosticCleanupResult,
        DiagnosticTaskResult,
        DiagnosticPingResult,
        DiagnosticResponderResult;
export 'src/diagnostics/diagnostic_tasks.dart'
    show DiagnosticTaskOptions, MeshchanPingTask, MeshchanResponderTask;
export 'src/diagnostics/ping_pong.dart'
    show
        diagnosticDataType,
        diagnosticHeaderLength,
        DiagnosticKind,
        MeshchanDiagnosticMessage,
        DiagnosticDecodeStatus,
        DiagnosticDecodeReason,
        DiagnosticDecodeResult,
        encodeDiagnosticPayload,
        decodeDiagnosticPayload,
        classifyDiagnosticDatagram,
        createDiagnosticPong,
        matchesDiagnosticPong,
        maxDiagnosticContentLengthForRoute;
export 'src/protocol/companion_messages.dart'
    show
        maxChannelDataPayloadLength,
        maxChannelDataPayloadLengthForRoute,
        encodeAppStart,
        encodeDeviceQuery,
        encodeSendChannelData,
        encodeSyncNextMessage,
        decodeCompanionResponse,
        CompanionResponse,
        SelfInfoResponse,
        DeviceInfoResponse,
        DeviceErrorResponse,
        OkResponse,
        MessageWaitingResponse,
        NoMoreMessagesResponse,
        ChannelDataResponse,
        QueuedMessageResponse,
        QueuedMessageKind,
        UnhandledCompanionResponse,
        CompanionProtocolException,
        CompanionProtocolExceptionKind;
export 'src/protocol/serial_framing.dart'
    show
        maxSerialFrameContentLength,
        encodeSerialFrame,
        SerialFrameDecoder,
        SerialFrameDecodeResult,
        SerialFrameDecodeError,
        SerialFrameDecodeErrorKind;
export 'src/serial_ports.dart'
    show SerialPortDescription, SerialPortFailure, SerialPorts;
export 'src/session/meshcore_session.dart'
    show
        meshCoreSessionAppTargetVersion,
        MeshCoreSession,
        MeshCoreSessionInfo,
        MeshCoreSessionState,
        MeshCoreSessionFailure,
        MeshCoreSessionFailureKind,
        MeshCoreSessionQueueFull,
        MeshCoreSessionCommandFailure,
        MeshCoreReception,
        MeshCoreReceptionResult,
        MeshCoreReceptionStopReason,
        MeshCoreSessionEvent,
        MeshCoreSessionStateChanged,
        MeshCoreSessionUnassociatedResponse,
        MeshCoreSessionFailed;
export 'src/transport/companion_transport.dart'
    show CompanionTransport, GuardedCompanionTransport;
export 'src/transport/companion_deadline.dart'
    show
        CompanionDeadlineKind,
        CompanionDeadline,
        CompanionDeadlineExpired,
        CompanionTransportDisconnected,
        CompanionDeadlineClock,
        CompanionAccessDeadline,
        ExpiringCompanionTransport,
        LayeredCompanionTransport,
        ProcessCompanionDeadlineClock,
        CompanionCommandDisposition,
        DeadlineCompanionTransport;
export 'src/transport/companion_transport_factory.dart'
    show
        CompanionTransportFactory,
        UnsupportedCompanionTransportException,
        createCompanionTransportFactory;
export 'src/transport/serial_transport.dart'
    show
        SerialTransport,
        SerialTransportFailure,
        SerialTransportFailureKind,
        UsbInitializationTransport,
        createUsbCompanionTransport;
export 'src/link_evidence.dart' hide beginGuardedWrite;
export 'src/transport/tcp_transport.dart' show TcpTransportFailure;
