import 'dart:convert';
import 'dart:typed_data';

import 'package:checks/checks.dart';
import 'package:chromalib/chromalib.dart';
import 'package:test/test.dart';

void main() {
  for (final (Uint8List, String, String) sample in [
    (IccRgbProfiles.srgb, 'sRGB IEC61966-2.1', 'c575d6d9efee8003ef2d58e469b77a8624d6c1fc5f4639be81c0efcc9369b8b5'),
    (IccRgbProfiles.adobeRgb1998, 'Adobe RGB (1998)', '39a75e4a172e1b8e7288b003818f3af421a788de2ca44c77a6fb26e88fe0a3d5'),
    (IccRgbProfiles.proPhotoRgb, 'ProPhoto RGB', '0edb6b0dff3dac595437b427ab7ac0df820cd71235598f18a654136f946d7c1a'),
  ]) {
    test('${sample.$2} retains the pre-extraction export payload', () {
      final IccProfileMetadata metadata = IccProfileMetadata.fromBytes(sample.$1);

      check(metadata.fingerprint).equals(sample.$3);
      check(metadata.description).equals(sample.$2);
      check(metadata.majorVersion).equals(4);
      check(metadata.profile.colorSpace).equals(IccColorSpace.rgb);
      check(metadata.connectionSpace).equals(IccColorSpace.xyz);
      check(metadata.mediaWhitePoint![1]).equals(1);
      check(metadata.mediaBlackPoint).isNull();
      check(() => sample.$1[0] = 0).throws<UnsupportedError>();
    });
  }

  test('owns declared bytes and retains identity despite trailing container data', () {
    final Uint8List source = Uint8List.fromList([...IccRgbProfiles.srgb, 17, 42]);
    final IccProfileMetadata metadata = IccProfileMetadata.fromBytes(source);
    source.fillRange(0, source.length, 0);

    check(metadata.bytes).deepEquals(IccRgbProfiles.srgb);
    check(metadata.fingerprint).equals(IccProfileMetadata.fromBytes(IccRgbProfiles.srgb).fingerprint);
    check(() => metadata.bytes[0] = 0).throws<UnsupportedError>();
    check(() => metadata.mediaWhitePoint![0] = 0).throws<UnsupportedError>();
  });

  test('reads multilingual text and physical media endpoints without a backend', () {
    const String description = 'Épreuve 印刷';
    final IccProfileMetadata metadata = IccProfileMetadata.fromBytes(
      _profile({
        'desc': _mluc(description),
        'wtpt': _xyz([0.95, 1, 0.82]),
        'bkpt': _xyz([0.01, 0.02, 0.03]),
      }),
    );

    check(metadata.description).equals(description);
    check(metadata.mediaWhitePoint![0]).isCloseTo(0.95, 1 / 65536);
    check(metadata.mediaBlackPoint![2]).isCloseTo(0.03, 1 / 65536);
  });

  for (final (String, IccColorSpace) space in [('GRAY', IccColorSpace.gray), ('Lab ', IccColorSpace.lab), ('XYZ ', IccColorSpace.xyz), ('CMYK', IccColorSpace.cmyk)]) {
    test('inspection supports ${space.$1} independently of application working-space policy', () {
      final IccProfileMetadata metadata = IccProfileMetadata.fromBytes(_profile({}, colorSpace: space.$1));
      check(metadata.profile.colorSpace).equals(space.$2);
      check(metadata.description).isNull();
    });
  }

  test('rejects truncated tables and out-of-bounds tags before reading them', () {
    for (final void Function(ByteData) corrupt in [
      (data) => data.setUint32(128, 4097, Endian.big),
      (data) => data.setUint32(128, 100, Endian.big),
      (data) => data.setUint32(136, 0xffffffff, Endian.big),
      (data) => data.setUint32(140, 0xffffffff, Endian.big),
      (data) => data.setUint32(136, 127, Endian.big),
      (data) => data.setUint32(140, 7, Endian.big),
      (data) => data.setUint8(8, 3),
      (data) => data.setUint32(20, 0, Endian.big),
    ]) {
      final Uint8List bytes = _profile({'desc': _mluc('Profile')});
      corrupt(ByteData.sublistView(bytes));
      check(() => IccProfileMetadata.fromBytes(bytes)).throws<IccException>();
    }
    check(() => IccProfileMetadata.fromBytes(Uint8List(64))).throws<IccException>();
  });

  test('malformed optional text and XYZ metadata return absent values', () {
    final Uint8List description = _mluc('Profile');
    ByteData.sublistView(description).setUint32(24, 0xfffffff0, Endian.big);
    final IccProfileMetadata metadata = IccProfileMetadata.fromBytes(_profile({'desc': description, 'wtpt': Uint8List(8)}));
    check(metadata.description).isNull();
    check(metadata.mediaWhitePoint).isNull();
  });
}

/// Builds a minimal profile envelope around independently supplied test tags.
Uint8List _profile(Map<String, Uint8List> tags, {String colorSpace = 'RGB '}) {
  final int tableEnd = 132 + tags.length * 12;
  final Uint8List bytes = Uint8List(tableEnd + tags.values.fold<int>(0, (sum, data) => sum + data.length));
  final ByteData view = ByteData.sublistView(bytes)
    ..setUint32(0, bytes.length, Endian.big)
    ..setUint8(8, 4)
    ..setUint32(128, tags.length, Endian.big);
  bytes.setRange(16, 20, ascii.encode(colorSpace));
  bytes.setRange(20, 24, ascii.encode('XYZ '));
  bytes.setRange(36, 40, ascii.encode('acsp'));
  int offset = tableEnd;
  int entry = 132;
  for (final MapEntry<String, Uint8List> tag in tags.entries) {
    bytes.setRange(entry, entry + 4, ascii.encode(tag.key));
    view
      ..setUint32(entry + 4, offset, Endian.big)
      ..setUint32(entry + 8, tag.value.length, Endian.big);
    bytes.setRange(offset, offset + tag.value.length, tag.value);
    offset += tag.value.length;
    entry += 12;
  }
  return bytes;
}

/// Encodes a multilingual description with one UTF-16BE record.
Uint8List _mluc(String text) {
  final Uint8List bytes = Uint8List(28 + text.length * 2);
  bytes.setRange(0, 4, ascii.encode('mluc'));
  final ByteData view = ByteData.sublistView(bytes)
    ..setUint32(8, 1, Endian.big)
    ..setUint32(12, 12, Endian.big)
    ..setUint32(20, text.length * 2, Endian.big)
    ..setUint32(24, 28, Endian.big);
  for (int index = 0; index < text.length; index++) {
    view.setUint16(28 + index * 2, text.codeUnitAt(index), Endian.big);
  }
  return bytes;
}

/// Encodes one physical XYZ triple as ICC signed 15.16 components.
Uint8List _xyz(List<double> values) {
  final Uint8List bytes = Uint8List(20);
  bytes.setRange(0, 4, ascii.encode('XYZ '));
  final ByteData view = ByteData.sublistView(bytes);
  for (int index = 0; index < 3; index++) {
    view.setInt32(8 + index * 4, (values[index] * 65536).round(), Endian.big);
  }
  return bytes;
}
