// Native algorithms called by the existing Flutter controllers. This is not
// an app, web view or another VPN backend. OS tunnel ownership is unchanged.
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:io';
import 'dart:typed_data';

import 'package:ffi/ffi.dart';

typedef _RankNative =
    ffi.Double Function(
      ffi.Int32,
      ffi.Double,
      ffi.Double,
      ffi.Double,
      ffi.Uint8,
    );
typedef _RankDart = double Function(int, double, double, double, int);
typedef _VerdictNative =
    ffi.Uint8 Function(
      ffi.Uint8,
      ffi.Int64,
      ffi.Int64,
      ffi.Int64,
      ffi.Uint8,
      ffi.Uint8,
    );
typedef _VerdictDart = int Function(int, int, int, int, int, int);
typedef _RenderNative =
    ffi.Int32 Function(
      ffi.Pointer<ffi.Uint8>,
      ffi.Uint32,
      ffi.Pointer<ffi.Uint8>,
      ffi.Uint32,
    );
typedef _RenderDart =
    int Function(ffi.Pointer<ffi.Uint8>, int, ffi.Pointer<ffi.Uint8>, int);

final class GlukNative {
  GlukNative._(ffi.DynamicLibrary lib)
    : rankAbi = lib.lookupFunction<_RankNative, _RankDart>('gluk_rank_v1'),
      verdictAbi = lib.lookupFunction<_VerdictNative, _VerdictDart>(
        'gluk_tunnel_verdict_v1',
      ),
      _render = lib.lookupFunction<_RenderNative, _RenderDart>(
        'gluk_wg_render_v1',
      );

  static GlukNative? _open() {
    String? libPath;
    if (Platform.isAndroid) {
      libPath = 'libglukvpn_core.so';
    } else if (Platform.isWindows) {
      // Absolute path next to the installed runner; never resolve over PATH.
      libPath =
          File(Platform.resolvedExecutable).parent.path + r'\glukvpn_core.dll';
    } else if (Platform.isLinux &&
        const bool.fromEnvironment('GLUK_NATIVE_HOST_TEST')) {
      libPath = Platform.environment['GLUK_NATIVE_TEST_LIB'];
    }
    if (libPath == null) return null;

    final ffi.DynamicLibrary lib = ffi.DynamicLibrary.open(libPath);
    final abi = lib.lookupFunction<ffi.Uint32 Function(), int Function()>(
      'gluk_abi_v1',
    );
    if (abi() != 1) {
      throw StateError('GlukVPN native core ABI mismatch');
    }
    return GlukNative._(lib);
  }

  static final GlukNative? instance = (() {
    try {
      return _open();
    } on ArgumentError {
      if (const bool.fromEnvironment('GLUK_REQUIRE_RUST')) {
        throw StateError(
          'GlukVPN native core is missing; reinstall this build.',
        );
      }
      // Original Flutter test hosts have no target binary. Native builds
      // always set GLUK_REQUIRE_RUST and cannot silently use the fallback.
      return null;
    }
  })();

  static void requireForProduction() {
    if (const bool.fromEnvironment('GLUK_REQUIRE_RUST') && instance == null) {
      throw StateError('GlukVPN native core is unavailable on this platform.');
    }
  }

  final _RankDart rankAbi;
  final _VerdictDart verdictAbi;
  final _RenderDart _render;

  String renderWireGuard(List<String> fields) {
    final int maxField = 4096;
    if (fields.length != 8 ||
        fields.any(
          (f) =>
              f.length > maxField || f.codeUnits.any((c) => c < 32 || c > 126),
        )) {
      throw const FormatException('Invalid WireGuard field');
    }
    // Avoid a second heap copy of the private key in a serialized Dart string.
    final int n = fields.fold<int>(7, (sum, field) => sum + field.length);
    if (n > 16384)
      throw const FormatException('WireGuard profile is too large');
    final int cap = n + 512;
    return using((Arena arena) {
      final ffi.Pointer<ffi.Uint8> input = arena<ffi.Uint8>(n);
      final ffi.Pointer<ffi.Uint8> output = arena<ffi.Uint8>(cap);
      final Uint8List inBytes = input.asTypedList(n);
      final Uint8List outBytes = output.asTypedList(cap);
      int offset = 0;
      try {
        for (int i = 0; i < fields.length; i++) {
          if (i != 0) inBytes[offset++] = 10;
          for (final c in fields[i].codeUnits) {
            inBytes[offset++] = c;
          }
        }
        final int used = _render(input, n, output, cap);
        if (used < 1 || used > cap) {
          throw const FormatException('Invalid WireGuard profile');
        }
        // The OS plugin must receive this string. Do not log it.
        return utf8.decode(Uint8List.sublistView(outBytes, 0, used));
      } finally {
        inBytes.fillRange(0, n, 0);
        outBytes.fillRange(0, cap, 0);
      }
    });
  }
}
