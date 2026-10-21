@TestOn('vm')
library;

import 'dart:convert';
import 'dart:io';
import 'dart:typed_data';

import 'package:chromalib/chromalib.dart';
import 'package:crypto/crypto.dart';
import 'package:test/test.dart';

/// Checks external profile metadata and Pillow/Little CMS color references.
void main() {
  const String root = 'test/fixtures/artcraft_icc';
  final Map<String, dynamic> manifest = jsonDecode(File('$root/manifest.json').readAsStringSync()) as Map<String, dynamic>;
  final Map<String, dynamic> reference = (jsonDecode(File('$root/reference.json').readAsStringSync()) as Map<String, dynamic>)['files'] as Map<String, dynamic>;
  for (final Map<String, dynamic> entry in (manifest['files'] as List<dynamic>).cast<Map<String, dynamic>>()) {
    final String path = entry['path'] as String;
    test('ArtCraft $path matches metadata and independent color samples', () {
      final Uint8List bytes = File('$root/$path').readAsBytesSync();
      expect(bytes.length, entry['size']);
      expect(sha256.convert(bytes).toString(), entry['sha256']);
      final IccProfileMetadata metadata = IccProfileMetadata.fromBytes(bytes);
      final Map<String, dynamic> oracle = reference[path] as Map<String, dynamic>;
      expect(metadata.bytes, bytes);
      expect(metadata.fingerprint, entry['sha256']);
      expect(metadata.description, oracle['description']);
      expect(metadata.majorVersion, entry['majorVersion']);
      final IccColorSpace colorSpace = switch (entry['colorSpace']) {
        'CMYK' => IccColorSpace.cmyk,
        'GRAY' => IccColorSpace.gray,
        'RGB' => IccColorSpace.rgb,
        _ => throw StateError('Unexpected corpus color space'),
      };
      expect(metadata.profile.colorSpace, colorSpace);
      expect(metadata.connectionSpace, entry['connectionSpace'] == 'Lab' ? IccColorSpace.lab : IccColorSpace.xyz);
      final Uint8List input = Uint8List.fromList((oracle['input'] as List<dynamic>).cast<int>());
      final Uint8List converted = transformPixels(
        input,
        sourceProfile: metadata.profile,
        sourceFormat: IccPixelFormat(colorSpace: colorSpace, sampleType: IccSampleType.uint8),
        destinationProfile: IccProfile.srgb,
        destinationFormat: const IccPixelFormat(colorSpace: IccColorSpace.rgb, sampleType: IccSampleType.uint8),
        options: const IccTransformOptions(renderingIntent: IccRenderingIntent.relativeColorimetric),
      );
      final List<int> expected = (oracle['rgb'] as List<dynamic>).cast<int>();
      expect(converted.length, expected.length);
      for (int index = 0; index < expected.length; index++) {
        // The two Little CMS builds can round a quantized component differently.
        expect(converted[index], closeTo(expected[index], 1), reason: '$path component $index');
      }
    });
  }
}
