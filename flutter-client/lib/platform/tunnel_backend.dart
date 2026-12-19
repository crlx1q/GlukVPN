/// Platform-neutral tunnel abstraction.
///
/// Shared code (controllers, UI) only ever talks to this interface. The
/// Android implementation wraps the existing `VpnService`; the Windows
/// implementation talks to the privileged C++ service over a named pipe.
///
/// Nothing in this file may import `dart:ffi`, `package:win32` or
/// `wireguard_flutter` — that is what keeps Android free of Windows deps.
library;

/// Coarse tunnel state as reported by the platform layer.
enum TunnelState {
  /// We have not asked yet, or the answer is not usable.
  unknown,

  /// No tunnel.
  disconnected,

  /// Adapter is coming up, handshake not confirmed yet.
  connecting,

  /// Adapter exists and the driver considers the peer live.
  connected,

  /// Tear-down in progress.
  disconnecting,

  /// The backend reported a hard failure.
  error,

  /// The backend itself is not reachable (service missing / stopped).
  unavailable,

  /// The user or the OS refused permission (Android VPN consent, UAC).
  denied,
}

/// Split tunnelling mode. Mirrors the C++ `SplitMode` enum.
enum SplitMode { allApps, onlySelected, excludeSelected }

String splitModeWire(SplitMode mode) {
  switch (mode) {
    case SplitMode.allApps:
      return 'all';
    case SplitMode.onlySelected:
      return 'only';
    case SplitMode.excludeSelected:
      return 'exclude';
  }
}

SplitMode splitModeFromWire(String? value) {
  switch (value) {
    case 'only':
      return SplitMode.onlySelected;
    case 'exclude':
      return SplitMode.excludeSelected;
    default:
      return SplitMode.allApps;
  }
}

/// Everything the UI needs to know about the live tunnel.
///
/// This is intentionally a plain value type so it can be constructed in tests
/// without touching any platform channel.
class TunnelSnapshot {
  const TunnelSnapshot({
    required this.state,
    this.sessionId,
    this.adapterName,
    this.luid,
    this.vpnIp,
    this.rxBytes = 0,
    this.txBytes = 0,
    this.lastHandshakeUnix = 0,
    this.sinceUnix = 0,
    this.killSwitchActive = false,
    this.splitEngine,
    this.errorCode,
    this.errorMessage,
  });

  final TunnelState state;
  final String? sessionId;
  final String? adapterName;
  final int? luid;
  final String? vpnIp;
  final int rxBytes;
  final int txBytes;

  /// Unix seconds of the last successful WireGuard handshake. 0 = never.
  final int lastHandshakeUnix;

  /// Unix seconds when the tunnel came up. 0 = unknown.
  final int sinceUnix;

  final bool killSwitchActive;
  final String? splitEngine;
  final String? errorCode;
  final String? errorMessage;

  static const TunnelSnapshot unknown =
      TunnelSnapshot(state: TunnelState.unknown);

  static const TunnelSnapshot down =
      TunnelSnapshot(state: TunnelState.disconnected);

  int get totalBytes => rxBytes + txBytes;

  bool get hasHandshake => lastHandshakeUnix > 0;

  /// Age of the last handshake. Returns null when there has never been one.
  Duration? handshakeAge(DateTime now) {
    if (lastHandshakeUnix <= 0) return null;
    final then =
        DateTime.fromMillisecondsSinceEpoch(lastHandshakeUnix * 1000, isUtc: true);
    final age = now.toUtc().difference(then);
    return age.isNegative ? Duration.zero : age;
  }

  Duration? uptime(DateTime now) {
    if (sinceUnix <= 0) return null;
    final then =
        DateTime.fromMillisecondsSinceEpoch(sinceUnix * 1000, isUtc: true);
    final up = now.toUtc().difference(then);
    return up.isNegative ? Duration.zero : up;
  }

  TunnelSnapshot copyWith({
    TunnelState? state,
    String? sessionId,
    String? adapterName,
    int? luid,
    String? vpnIp,
    int? rxBytes,
    int? txBytes,
    int? lastHandshakeUnix,
    int? sinceUnix,
    bool? killSwitchActive,
    String? splitEngine,
    String? errorCode,
    String? errorMessage,
  }) {
    return TunnelSnapshot(
      state: state ?? this.state,
      sessionId: sessionId ?? this.sessionId,
      adapterName: adapterName ?? this.adapterName,
      luid: luid ?? this.luid,
      vpnIp: vpnIp ?? this.vpnIp,
      rxBytes: rxBytes ?? this.rxBytes,
      txBytes: txBytes ?? this.txBytes,
      lastHandshakeUnix: lastHandshakeUnix ?? this.lastHandshakeUnix,
      sinceUnix: sinceUnix ?? this.sinceUnix,
      killSwitchActive: killSwitchActive ?? this.killSwitchActive,
      splitEngine: splitEngine ?? this.splitEngine,
      errorCode: errorCode ?? this.errorCode,
      errorMessage: errorMessage ?? this.errorMessage,
    );
  }

  @override
  String toString() =>
      'TunnelSnapshot(${state.name}, hs=$lastHandshakeUnix, rx=$rxBytes, '
      'tx=$txBytes, err=$errorCode)';
}

/// Outbound gateway for the sing-box engine on Windows.
///
/// When this is present the privileged service runs sing-box instead of the
/// WireGuard worker: packets leave the machine inside TLS, which the DPI
/// equipment used by providers in Kazakhstan cannot tell apart from an
/// ordinary HTTPS session. When it is absent nothing changes and the tunnel
/// is brought up from [wgConf] exactly as before.
class TunnelGateway {
  const TunnelGateway({
    required this.host,
    required this.port,
    required this.uuid,
    this.type = 'vless',
    this.sni,
    this.flow,
    this.insecure = false,
    this.security,
    this.publicKey,
    this.shortId,
  });

  final String host;
  final int port;
  final String uuid;
  final String type;
  final String? sni;
  final String? flow;
  final bool insecure;

  /// Explicit transport modes may only be used with a compatible service.
  /// An old profile has no mode and keeps the established IPC contract.
  final String? security;
  final String? publicKey;
  final String? shortId;
  bool get protected => security != null;

  bool get usable {
    if ((type != 'vless' && type.isNotEmpty) || host.isEmpty ||
        port < 1 || port > 65535 || uuid.isEmpty) return false;
    if (security == null) return publicKey == null && shortId == null;
    if (security == 'tls') {
      return !insecure && publicKey == null && shortId == null;
    }
    if (security != 'reality' || insecure || host != sni ||
        host.length > 253 || !host.contains('.') ||
        !RegExp(r'[a-z]').hasMatch(host) ||
        !host.split('.').every((label) =>
            RegExp(r'^[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?$').hasMatch(label)) ||
        !RegExp(r'^[0-9a-fA-F]{8}(?:-[0-9a-fA-F]{4}){3}-[0-9a-fA-F]{12}$').hasMatch(uuid) ||
        (flow != null && flow!.isNotEmpty && flow != 'xtls-rprx-vision')) {
      return false;
    }
    final key = publicKey;
    final id = shortId;
    return key != null && key.length == 43 && !RegExp(r'^A+$').hasMatch(key) &&
        RegExp(r'^[A-Za-z0-9_-]{42}[AEIMQUYcgkosw048]$').hasMatch(key) &&
        id != null && id.length >= 2 && id.length <= 16 && id.length.isEven &&
        RegExp(r'^[0-9a-fA-F]+$').hasMatch(id);
  }

  Map<String, dynamic> toWire() => <String, dynamic>{
    'type': type, 'host': host, 'port': port, 'uuid': uuid,
    if (sni != null && sni!.isNotEmpty) 'sni': sni,
    if (flow != null && flow!.isNotEmpty) 'flow': flow,
    if (protected || insecure) 'insecure': insecure,
    if (protected) 'security': security,
    if (security == 'reality') 'reality': <String, dynamic>{
      'publicKey': publicKey, 'shortId': shortId,
    },
  };

  /// Unadvertised nodes remain on WireGuard. A present explicit profile is
  /// validated strictly; invalid explicit profiles never downgrade.
  static TunnelGateway? fromJson(Map<String, dynamic>? json) {
    if (json == null || json.isEmpty) return null;
    String? string(Object? v) => v is String ? v : null;
    final rawMode = json['security'];
    final rawBinding = json['reality'];
    final explicit = json.containsKey('security') || json.containsKey('reality');
    final mode = string(rawMode);
    final binding = rawBinding is Map<String, dynamic> ? rawBinding : null;
    final rawPort = json['port'];
    final gateway = TunnelGateway(
      host: (string(json['host']) ?? '').trim(),
      port: rawPort is int ? rawPort : int.tryParse('$rawPort') ?? 0,
      uuid: (string(json['uuid']) ?? '').trim(),
      type: string(json['type']) ?? 'vless',
      sni: string(json['sni']),
      flow: string(json['flow']),
      insecure: json['insecure'] == true,
      security: mode,
      publicKey: string(binding?['publicKey']),
      shortId: string(binding?['shortId']),
    );
    if (explicit && (mode == null ||
        (json.containsKey('insecure') && json['insecure'] is! bool) ||
        (json.containsKey('type') && json['type'] is! String) ||
        (json.containsKey('flow') && json['flow'] is! String) ||
        (mode == 'reality' && binding == null) ||
        (mode != 'reality' && json.containsKey('reality')) ||
        !gateway.usable)) {
      throw const FormatException('Invalid protected gateway profile');
    }
    return gateway.usable ? gateway : null;
  }
}

/// Options passed when bringing a tunnel up.
class TunnelUpOptions {
  const TunnelUpOptions({
    this.adapterName = 'GlukVPN',
    this.killSwitch = false,
    this.dns = const <String>[],
    this.mtu,
    this.splitMode = SplitMode.allApps,
    this.splitApps = const <String>[],
    this.bypassRoutes = const <String>[],
    this.endpointIps = const <String>[],
    this.gateway,
    this.keepAlive = true,
  });

  final String adapterName;
  final bool killSwitch;
  final List<String> dns;
  final int? mtu;
  final SplitMode splitMode;
  final List<String> splitApps;
  final List<String> bypassRoutes;

  /// Server endpoint IPs that must stay reachable outside the tunnel,
  /// otherwise the kill switch would strangle our own handshake.
  final List<String> endpointIps;

  /// TLS gateway for the sing-box engine. Null keeps the WireGuard worker.
  final TunnelGateway? gateway;

  final bool keepAlive;
}

/// Result of a backend operation. Never throws for expected failures — the
/// caller maps [errorCode] onto a user-facing connection phase.
class TunnelResult {
  const TunnelResult.ok(this.snapshot)
      : errorCode = null,
        errorMessage = null;

  const TunnelResult.failure(this.errorCode, this.errorMessage, {this.snapshot});

  final TunnelSnapshot? snapshot;
  final String? errorCode;
  final String? errorMessage;

  bool get ok => errorCode == null;
}

/// The contract every platform must satisfy.
abstract class TunnelBackend {
  /// Cheap probe: is the backend usable at all right now?
  Future<bool> isAvailable();

  /// Bring the tunnel up from a wg-quick style configuration.
  ///
  /// [wgConf] is produced by the existing `TunnelConfig.toWgQuickConfig()`,
  /// which already emits exactly the format both Android and `tunnel.dll`
  /// expect. That shared helper is why this port was cheap.
  Future<TunnelResult> up({
    required String wgConf,
    required String sessionId,
    TunnelUpOptions options = const TunnelUpOptions(),
  });

  /// Tear the tunnel down.
  Future<TunnelResult> down();

  /// Poll current state. Must be safe to call frequently.
  Future<TunnelSnapshot> status();

  /// Change split tunnelling without a full reconnect where possible.
  /// May return `reconnect_required`.
  Future<TunnelResult> setSplit({
    required SplitMode mode,
    List<String> apps = const <String>[],
    List<String> bypassRoutes = const <String>[],
  });

  /// Release any resources. Does not imply disconnecting.
  Future<void> dispose() async {}
}
