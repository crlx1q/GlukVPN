import '../../platform/tunnel_backend.dart';
import '../logic/connection_phase.dart';
import 'clash_metrics.dart';
import 'tunnel_ipc.dart';

/// What the service told us about itself during the handshake.
class TunnelServiceInfo {
  const TunnelServiceInfo({
    required this.serviceVersion,
    required this.protocolVersion,
    required this.driver,
    required this.splitEngine,
    required this.driverReady,
    required this.perAppRedirectSupported,
    this.protectedProfiles = false,
  });

  final String serviceVersion;
  final int protocolVersion;

  /// e.g. "wireguard-nt".
  final String driver;

  /// "wfp-guard" (default) or "windivert" when the optional module is built.
  final String splitEngine;

  /// False when tunnel.dll / wireguard.dll are missing from the install.
  final bool driverReady;

  /// Only true with a redirect-capable engine. Drives the honest wording in
  /// the split-tunnelling settings page.
  final bool perAppRedirectSupported;

  final bool protectedProfiles;

  bool get compatible => protocolVersion == kTunnelProtocolVersion;
}

/// Windows implementation of [TunnelBackend].
///
/// Talks to GlukVpnTunnelService.exe over a named pipe. All privileged work
/// (adapter creation, routing, WFP filters) happens in that service, so the
/// Flutter process never needs to be elevated after install.
class WindowsTunnelClient
    implements TunnelBackend, TunnelEngineReporter, TunnelMetricsReporter {
  WindowsTunnelClient({
    TunnelPipe? pipe,
    String pipeName = 'GlukVPN.tunnel',
  }) : _pipe = pipe ?? TunnelPipe(pipeName: pipeName);

  final TunnelPipe _pipe;

  TunnelServiceInfo? _info;
  String? _lastError;
  String? _engine;
  int _clashPort = 0;
  String _clashSecret = '';
  String? _protectedSession;
  String? _protectedMode;

  TunnelServiceInfo? get info => _info;
  String? get lastError => _lastError;

  /// ROUND 26: `sing-box` or `wireguard`, from the `engine` field the service
  /// adds to every status reply. Null until the service has said, or with a
  /// service from before the field existed. Kept here rather than on
  /// [TunnelSnapshot] because that type is shared with Android, which has no
  /// engine to report.
  @override
  String? get reportedEngine => _engine;

  /// ROUND 28: the loopback Clash controller of the live sing-box session.
  ///
  /// Null on the WireGuard engine, on a service older than round 28, and once
  /// the tunnel is down - the service zeroes the port in its `down` handling,
  /// so a caller can never be left polling a controller that has gone away.
  @override
  TunnelMetricsEndpoint? get reportedMetricsEndpoint {
    if (_clashPort <= 0) return null;
    return TunnelMetricsEndpoint(port: _clashPort, secret: _clashSecret);
  }

  /// Remembers the engine named in [payload], if any.
  void _noteEngine(Map<String, dynamic>? payload) {
    final Object? raw = payload?['engine'];
    if (raw is String && raw.isNotEmpty) _engine = raw;

    // The metrics endpoint travels in the same replies. Unlike the engine name
    // it is *not* sticky: a reply that omits it, or reports 0, means there is
    // no controller to talk to right now, and remembering the last one would
    // send the caller at a dead port for the rest of the process.
    final Object? port = payload?['clashPort'];
    final Object? secret = payload?['clashSecret'];
    if (payload != null && payload.containsKey('clashPort')) {
      _clashPort = port is num ? port.toInt() : 0;
      _clashSecret = secret is String ? secret : '';
    }
  }

  @override
  Future<bool> isAvailable() async {
    final info = await hello();
    return info != null && info.compatible;
  }

  /// Handshake. Cached unless [force] is set.
  Future<TunnelServiceInfo?> hello({bool force = false}) async {
    if (_info != null && !force) return _info;

    final reply = await _pipe.send(<String, dynamic>{
      'op': 'hello',
      'v': kTunnelProtocolVersion,
    });

    if (!reply.ok) {
      _lastError = reply.errorCode;
      _info = null;
      return null;
    }

    final payload = reply.payload!;
    if (payload['ok'] != true) {
      _lastError = _errorCodeOf(payload);
      _info = null;
      return null;
    }

    _info = TunnelServiceInfo(
      serviceVersion: (payload['serviceVersion'] as String?) ?? '0.0.0',
      protocolVersion: _asInt(payload['protocolVersion']) ?? 0,
      driver: (payload['driver'] as String?) ?? 'unknown',
      splitEngine: (payload['splitEngine'] as String?) ?? 'wfp-guard',
      driverReady: payload['driverReady'] == true,
      perAppRedirectSupported: payload['perAppRedirect'] == true,
      protectedProfiles: payload['vlessReality'] == true &&
          payload['protectedProfileRpc'] == true,
    );
    _noteEngine(payload);
    _lastError = null;
    return _info;
  }

  @override
  Future<TunnelResult> up({
    required String wgConf,
    required String sessionId,
    TunnelUpOptions options = const TunnelUpOptions(),
  }) async {
    final gateway = options.gateway;
    final protected = gateway?.protected == true;
    if (protected) {
      if (!gateway!.usable || options.killSwitch || wgConf.isNotEmpty) {
        return const TunnelResult.failure(
          'unsupported_gateway',
          'The protected gateway is incompatible with the current configuration.',
        );
      }
      // Re-read capabilities, since a service could have been updated or
      // rolled back while this Flutter process was in the tray.
      final service = await hello(force: true);
      if (service == null || !service.compatible || !service.protectedProfiles) {
        return const TunnelResult.failure(
          'unsupported_gateway', 'The installed tunnel service does not support this profile.',
        );
      }
    }
    final reply = await _pipe.send(<String, dynamic>{
      // Unknown to old services even if one replaces the service after hello.
      'op': protected ? 'up-protected' : 'up',
      'v': kTunnelProtocolVersion,
      'sessionId': sessionId,
      'adapter': options.adapterName,
      'conf': wgConf,
      'killSwitch': options.killSwitch,
      'dns': options.dns,
      if (options.mtu != null) 'mtu': options.mtu,
      // ROUND 24: flat keys, because those are the ones the service reads.
      // The nested "split" object sent here before was silently ignored, so
      // no split mode and no bypass route has ever reached the tunnel - and
      // sing-box needs the bypass prefixes to keep the LAN out of the TUN.
      'splitMode': splitModeWire(options.splitMode),
      'splitApps': options.splitApps,
      'bypassRoutes': options.bypassRoutes,
      'endpointIps': options.endpointIps,
      // Present only when the node advertised a TLS gateway. That is what
      // makes the service start sing-box instead of the WireGuard worker.
      if (options.gateway != null) 'gateway': options.gateway!.toWire(),
    });

    final result = _resultFrom(reply);
    if (protected && result.ok) {
      final payload = reply.payload;
      final sameSession = payload?['sessionId'] == sessionId;
      if (!sameSession || payload?['gatewaySecurity'] != gateway!.security ||
          payload?['engine'] != 'sing-box') {
        // Tear down only the session just acknowledged as ours, never one
        // belonging to an unrelated app/controller connection.
        if (sameSession) {
          await _pipe.send(<String, dynamic>{
            'op': 'down-owned',
            'v': kTunnelProtocolVersion,
            'expectedSessionId': sessionId,
          });
        }
        return const TunnelResult.failure(
          'unsupported_gateway', 'The service did not confirm the requested protected gateway.',
        );
      }
    }
    if (result.ok) {
      _protectedSession = protected ? sessionId : null;
      _protectedMode = protected ? gateway!.security : null;
    }
    return result;
  }

  @override
  Future<TunnelResult> down() async {
    final session = _protectedSession;
    final reply = await _pipe.send(<String, dynamic>{
      'op': session == null ? 'down' : 'down-owned',
      'v': kTunnelProtocolVersion,
      if (session != null) 'expectedSessionId': session,
    });
    final result = _resultFrom(reply);
    if (result.ok && _protectedSession == session) {
      _protectedSession = null;
      _protectedMode = null;
    }
    return result;
  }

  @override
  Future<TunnelSnapshot> status() async {
    final reply = await _pipe.send(<String, dynamic>{
      'op': 'status',
      'v': kTunnelProtocolVersion,
    });

    if (!reply.ok) {
      return TunnelSnapshot(
        state: _stateForTransportError(reply.errorCode),
        errorCode: reply.errorCode,
        errorMessage: reply.errorMessage,
      );
    }

    final payload = reply.payload!;
    final snapshot = parseStatus(payload);
    if (_protectedSession != null &&
        (snapshot.state == TunnelState.connecting ||
          snapshot.state == TunnelState.connected) &&
        (payload['sessionId'] != _protectedSession ||
          payload['gatewaySecurity'] != _protectedMode ||
          payload['engine'] != 'sing-box')) {
      return const TunnelSnapshot(
        state: TunnelState.error, errorCode: 'unsupported_gateway',
        errorMessage: 'The service reports a different protected session.',
      );
    }
    _noteEngine(payload);
    return snapshot;
  }

  @override
  Future<TunnelResult> setSplit({
    required SplitMode mode,
    List<String> apps = const <String>[],
    List<String> bypassRoutes = const <String>[],
  }) async {
    final reply = await _pipe.send(<String, dynamic>{
      'op': 'set-split',
      'v': kTunnelProtocolVersion,
      'mode': splitModeWire(mode),
      'apps': apps,
      'bypassRoutes': bypassRoutes,
    });
    return _resultFrom(reply);
  }

  @override
  Future<void> dispose() async {
    _info = null;
  }

  // ---------------------------------------------------------------------

  TunnelResult _resultFrom(PipeReply reply) {
    if (!reply.ok) {
      return TunnelResult.failure(
        reply.errorCode,
        reply.errorMessage,
        snapshot: TunnelSnapshot(
          state: _stateForTransportError(reply.errorCode),
          errorCode: reply.errorCode,
          errorMessage: reply.errorMessage,
        ),
      );
    }

    final payload = reply.payload!;
    _noteEngine(payload);
    if (payload['ok'] != true) {
      final code = _errorCodeOf(payload);
      return TunnelResult.failure(
        code,
        _errorMessageOf(payload),
        snapshot: parseStatus(payload).copyWith(
          state: TunnelState.error,
          errorCode: code,
        ),
      );
    }

    return TunnelResult.ok(parseStatus(payload));
  }

  /// Converts a status reply body into a snapshot.
  ///
  /// Static and side-effect free so tests can exercise it with literal maps.
  static TunnelSnapshot parseStatus(Map<String, dynamic> body) {
    return TunnelSnapshot(
      state: _parseState(body['state'] as String?),
      sessionId: body['sessionId'] as String?,
      adapterName: body['adapter'] as String?,
      luid: _asInt(body['luid']),
      vpnIp: body['vpnIp'] as String?,
      rxBytes: _asInt(body['rxBytes']) ?? 0,
      txBytes: _asInt(body['txBytes']) ?? 0,
      lastHandshakeUnix: _asInt(body['lastHandshakeUnix']) ?? 0,
      sinceUnix: _asInt(body['since']) ?? 0,
      killSwitchActive: body['killSwitch'] == true,
      splitEngine: body['splitEngine'] as String?,
      errorCode: _errorCodeOf(body),
      errorMessage: _errorMessageOf(body),
    );
  }

  static TunnelState _parseState(String? raw) {
    switch (raw) {
      case 'connected':
        return TunnelState.connected;
      case 'starting':
        return TunnelState.connecting;
      case 'down':
        return TunnelState.disconnected;
      case 'lost':
        // A dropped tunnel is still "connected" from the adapter's point of
        // view; the verifier decides via handshake age. Report it as an
        // error state so the controller can react immediately.
        return TunnelState.error;
      case 'error':
        return TunnelState.error;
      default:
        return TunnelState.unknown;
    }
  }

  static TunnelState _stateForTransportError(String? code) {
    switch (code) {
      case 'service_unavailable':
        return TunnelState.unavailable;
      case 'pipe_denied':
        return TunnelState.denied;
      default:
        return TunnelState.unavailable;
    }
  }

  // The service uses two shapes: a rejected request answers with a nested
  // `error: {code, message}` object, while a status body that describes a
  // tunnel that failed on its own carries flat `errorCode` / `errorMessage`
  // keys (FillStatus in pipe_server.cpp). ROUND 26: both are read, so the
  // service's own explanation - "sing-box.exe is missing next to the service"
  // - reaches the UI instead of a bare tunnel_error.

  static String? _errorCodeOf(Map<String, dynamic> body) {
    final error = body['error'];
    if (error is Map) return error['code'] as String?;
    final flat = body['errorCode'];
    if (flat is String && flat.isNotEmpty) return flat;
    return null;
  }

  static String? _errorMessageOf(Map<String, dynamic> body) {
    final error = body['error'];
    if (error is Map) return error['message'] as String?;
    final flat = body['errorMessage'];
    if (flat is String && flat.isNotEmpty) return flat;
    return null;
  }

  static int? _asInt(Object? value) {
    if (value is int) return value;
    if (value is num) return value.toInt();
    if (value is String) return int.tryParse(value);
    return null;
  }
}
