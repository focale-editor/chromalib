@TestOn('browser')
library;

import 'dart:js_interop';
import 'dart:typed_data';

import 'package:checks/checks.dart';
import 'package:chromalib/chromalib.dart';
import 'package:test/test.dart';
import 'package:web/web.dart' as web;

/// Exercises immutable embedded profiles through the actual WASM backend.
void main() {
  setUpAll(() => ChromaLib.initialize(assetBaseUrl: '../assets/web/'));

  test('embedded profiles retain ownership and work in both directions', () async {
    final web.Response response = await web.window.fetch('fixtures/srgb.icc'.toJS).toDart;
    check(response.ok).isTrue();
    final Uint8List bytes = (await response.arrayBuffer().toDart).toDart.asUint8List();
    final IccProfile profile = IccProfile.fromBytes(bytes);
    bytes.fillRange(0, bytes.lengthInBytes, 0);
    check(() => profile.bytes![0] = 0).throws<UnsupportedError>();
    final Uint8List source = Uint8List.fromList([81, 144, 233]);

    for (final bool embeddedSource in [true, false]) {
      final Uint8List output = transformPixels(
        source.asUnmodifiableView(),
        sourceProfile: embeddedSource ? profile : IccProfile.srgb,
        sourceFormat: const IccPixelFormat(colorSpace: IccColorSpace.rgb, sampleType: IccSampleType.uint8),
        destinationProfile: embeddedSource ? IccProfile.srgb : profile,
        destinationFormat: const IccPixelFormat(colorSpace: IccColorSpace.rgb, sampleType: IccSampleType.uint8),
      );
      check(output).deepEquals(source);
    }
  });

  test('read-only pixel slices cross multiple WASM blocks', () {
    const int count = 65537;
    final Uint8List storage = Uint8List((count + 2) * 3);
    for (int offset = 0; offset < storage.length; offset += 3) {
      storage.setRange(offset, offset + 3, [81, 144, 233]);
    }
    final Uint8List input = Uint8List.sublistView(storage, 3, storage.length - 3).asUnmodifiableView();
    final Uint8List output = transformPixels(
      input,
      sourceProfile: IccProfile.srgb,
      sourceFormat: const IccPixelFormat(colorSpace: IccColorSpace.rgb, sampleType: IccSampleType.uint8),
      destinationProfile: IccProfile.srgb,
      destinationFormat: const IccPixelFormat(colorSpace: IccColorSpace.rgb, sampleType: IccSampleType.uint8),
    );
    check(output).deepEquals(input);
    check(storage.sublist(0, 3)).deepEquals([81, 144, 233]);
    check(storage.sublist(storage.length - 3)).deepEquals([81, 144, 233]);
  });
}
