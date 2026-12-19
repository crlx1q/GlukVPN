import 'package:flutter_test/flutter_test.dart';
import 'package:glukvpn/platform/tunnel_backend.dart';

void main() {
  Map<String, dynamic> make() => {
    'host': 'edge.example.test',
    'sni': 'edge.example.test',
    'port': 443,
    'uuid': '00000000-0000-4000-8000-000000000001',
    'security': 'reality',
    'reality': {
      'publicKey': 'AwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwMDAwM',
      'shortId': '12ab',
    },
  };
  test('valid issuance survives IPC with explicit non-insecure binding', () {
    final g = TunnelGateway.fromJson(make())!;
    expect(g.protected, isTrue);
    expect(g.usable, isTrue);
    expect(g.toWire()['security'], 'reality');
    expect(g.toWire()['insecure'], isFalse);
    expect(g.toWire()['reality'], make()['reality']);
  });
  test(
    'missing profile and supported legacy gateway preserve old semantics',
    () {
      expect(TunnelGateway.fromJson({}), isNull);
      final legacy = make()
        ..remove('security')
        ..remove('reality');
      final g = TunnelGateway.fromJson(legacy)!;
      expect(g.protected, isFalse);
      expect(g.toWire().containsKey('security'), isFalse);
    },
  );
  test('protected TLS remains distinct even when no binding is required', () {
    final profile = make()
      ..['security'] = 'tls'
      ..remove('reality');
    expect(TunnelGateway.fromJson(profile)!.protected, isTrue);
  });
  test('incomplete or altered profiles never fall back to WireGuard', () {
    for (final cfg in <Map<String, dynamic>>[
      make()..['security'] = null,
      make()..['security'] = 'legacy',
      make()..['security'] = 'tls',
      make()..['port'] = 65536,
      make()..['port'] = 44.3,
      make()..['sni'] = 'other.example.test',
      make()..['insecure'] = true,
      make()..['insecure'] = 'false',
      make()..remove('reality'),
      make()..['reality'] = {'shortId': '12ab'},
      make()..['reality'] = <String, Object?>{},
      make()
        ..['host'] = '127.0.0.1'
        ..['sni'] = '127.0.0.1',
      make()
        ..['host'] = '-edge.example.test'
        ..['sni'] = '-edge.example.test',
      make()..['flow'] = 'not-a-supported-flow',
    ]) {
      expect(() => TunnelGateway.fromJson(cfg), throwsFormatException);
    }
  });
}
