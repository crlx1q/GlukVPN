import 'package:flutter_test/flutter_test.dart';
import 'package:glukvpn/desktop/logic/connection_phase.dart';
import 'package:glukvpn/models/models.dart';
import 'package:glukvpn/native/gluk_native.dart';
import 'package:glukvpn/platform/tunnel_backend.dart';

void main() {
  test('original Flutter model calls the loaded Rust config renderer', () {
    if (!const bool.fromEnvironment('GLUK_NATIVE_HOST_TEST')) return;
    final core = GlukNative.instance;
    expect(core, isNotNull);
    expect(core!.rankAbi(20, 0, 100, 0, 0), closeTo(1, 1e-12));
    final tunnel = TunnelConfig.fromJson({
      'peerPublicKey': 'fixture-public-key',
      'interfaceAddress': '10.66.1.2/32',
      'dns': ['1.1.1.1'],
      'mtu': 1420,
      'endpoint': 'edge.example.test:51820',
      'allowedIps': ['0.0.0.0/0', '::/0'],
      'persistentKeepalive': 25,
    });
    final conf = tunnel.toWgQuickConfig(
      privateKeyBase64: 'fixture-private-key',
    );
    expect(conf, contains('AllowedIPs = 0.0.0.0/0, ::/0\n'));
    expect(conf, contains('\n[Peer]\nPublicKey = fixture-public-key\n'));
    expect(conf, contains('\nDNS = 1.1.1.1\n'));
    expect(
      () => tunnel.toWgQuickConfig(privateKeyBase64: 'malformed\nMTU = 10'),
      throwsFormatException,
    );
  });

  test('future clock does not pretend to be verified', () {
    final snapshot = TunnelSnapshot(
      state: TunnelState.connected,
      lastHandshakeUnix: 1040,
      rxBytes: 42,
    );
    final result = const TunnelVerifier().evaluate(
      snapshot: snapshot,
      now: DateTime.fromMillisecondsSinceEpoch(1000000, isUtc: true),
      serverStatus: const ServerTunnelStatus(
        peerReady: true,
        subscriptionActive: true,
      ),
    );
    expect(result.phase, ConnectionPhase.connecting);
    expect(result.reason, 'handshake_clock_invalid');
  });
}
