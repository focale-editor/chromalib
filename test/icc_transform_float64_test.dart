import 'dart:typed_data';

import 'package:checks/checks.dart';
import 'package:chromalib/chromalib.dart';
import 'package:test/test.dart';

void main() {
  setUpAll(() => ChromaLib.initialize(assetBaseUrl: '../assets/web/'));

  test('identity retains HDR values, alpha and immutable sliced input exactly', () {
    const IccPixelFormat format = IccPixelFormat(colorSpace: IccColorSpace.rgb, sampleType: IccSampleType.float64, hasAlpha: true);
    final IccTransform transform = _transform(format, format);
    final Float64List storage = Float64List.fromList([42, -0.25, 1.234567890123, 2.75, 0.5, 73]);
    final Float64List input = Float64List.sublistView(storage, 1, 5).asUnmodifiableView();

    final Float64List output = transform.convertFloat64(input);
    check(output).deepEquals(input);
    output[0] = 17;
    check(storage).deepEquals([42.0, -0.25, 1.234567890123, 2.75, 0.5, 73.0]);
  });

  test('writes only the caller-owned destination slice and permits disjoint views', () {
    final IccTransform transform = _transform(IccPixelFormat.rgbFloat64, IccPixelFormat.rgbFloat64);
    final Float64List storage = Float64List.fromList([0.1234567890123, 0.5, 1.5, 99, 99, 99, 42]);
    final Float64List input = Float64List.sublistView(storage, 0, 3);
    final Float64List output = Float64List.sublistView(storage, 3, 6);

    transform.convertFloat64Into(input, output);
    check(output).deepEquals(input);
    check(storage.last).equals(42);
    check(() => transform.convertFloat64Into(input, Float64List.sublistView(storage, 1, 4))).throws<ArgumentError>();
    check(() => transform.convertFloat64Into(input, Float64List(2))).throws<ArgumentError>();
    check(() => transform.convertFloat64(Float64List(2))).throws<ArgumentError>();
  });

  test('typed colour transforms match the byte API and respect channel counts', () {
    final IccTransform transform = IccTransform(
      sourceProfile: IccProfile.srgb,
      sourceFormat: IccPixelFormat.rgbFloat64,
      destinationProfile: IccProfile.grayGamma22,
      destinationFormat: const IccPixelFormat(colorSpace: IccColorSpace.gray, sampleType: IccSampleType.float64),
    );
    addTearDown(transform.close);
    final Float64List source = Float64List.fromList([0.2, 0.4, 0.8, 0.7, 0.5, 0.3]);
    final Uint8List bytes = _encode(source);
    final Uint8List expected = transform.convert(bytes);
    final Float64List allocated = transform.convertFloat64(source);
    final Float64List reused = Float64List(2);

    transform.convertFloat64Into(source, reused);

    check(allocated.length).equals(2);
    check(reused).deepEquals(allocated);
    check(_encode(allocated)).deepEquals(expected);
    check(transform.convertToFloat64(bytes)).deepEquals(allocated);
    check(transform.convertFromFloat64(source)).deepEquals(expected);
  });

  test('unaligned read-only byte input yields an independent typed buffer', () {
    final IccTransform transform = _transform(IccPixelFormat.rgbFloat64, IccPixelFormat.rgbFloat64);
    final Uint8List storage = Uint8List(27);
    final ByteData bytes = ByteData.sublistView(storage)
      ..setFloat64(3, -17.25, Endian.little)
      ..setFloat64(11, 0.125, Endian.little)
      ..setFloat64(19, 2.5, Endian.little);

    final Float64List output = transform.convertToFloat64(Uint8List.sublistView(storage, 3).asUnmodifiableView());

    check(output).deepEquals([-17.25, 0.125, 2.5]);
    output[0] = 10;
    check(bytes.getFloat64(3, Endian.little)).equals(-17.25);
    check(() => transform.convertToFloat64(Uint8List(7))).throws<ArgumentError>();
  });

  for (final (Uint8List, String) profile in [(IccRgbProfiles.srgb, 'sRGB'), (IccRgbProfiles.adobeRgb1998, 'Adobe RGB'), (IccRgbProfiles.proPhotoRgb, 'ProPhoto')]) {
    test('generated ${profile.$2} profile is usable in both native and browser transforms', () {
      final IccProfile embedded = IccProfileMetadata.fromBytes(profile.$1).profile;
      final IccTransform transform = IccTransform(
        sourceProfile: embedded,
        sourceFormat: IccPixelFormat.rgbFloat64,
        destinationProfile: IccProfile.xyzD50,
        destinationFormat: IccPixelFormat.xyzFloat64,
      );
      addTearDown(transform.close);
      final Float64List result = transform.convertFloat64(Float64List.fromList([1, 1, 1]));
      check(result[0]).isCloseTo(0.9642, 2e-4);
      check(result[1]).isCloseTo(1, 2e-4);
      // Historical sRGB exports use rounded Bradford-adapted colorants.
      check(result[2]).isCloseTo(0.8249, 5e-4);
    });
  }

  test('mixed byte and float64 endpoints preserve quantization and alpha', () {
    const IccPixelFormat floating = IccPixelFormat(colorSpace: IccColorSpace.rgb, sampleType: IccSampleType.float64, hasAlpha: true);
    final IccTransform decode = _transform(IccPixelFormat.rgba8, floating);
    final IccTransform encode = _transform(floating, IccPixelFormat.rgba8);
    final Uint8List source = Uint8List.fromList([51, 102, 204, 128]);

    final Float64List values = decode.convertToFloat64(source);

    check(encode.convertFromFloat64(values)).deepEquals(source);
    check(values[3]).equals(128 / 255);
    check(() => decode.convertFromFloat64(values)).throws<StateError>();
    check(() => encode.convertToFloat64(source)).throws<StateError>();
    check(() => decode.convertFloat64Into(values, Float64List(4))).throws<StateError>();
  });

  test('empty buffers and use after close follow the byte API contract', () {
    final IccTransform transform = _transform(IccPixelFormat.rgbFloat64, IccPixelFormat.rgbFloat64);
    check(transform.convertFloat64(Float64List(0))).isEmpty();
    transform.convertFloat64Into(Float64List(0), Float64List(0));
    transform.close();
    check(() => transform.convertFloat64(Float64List(3))).throws<StateError>();
    check(() => transform.convertFloat64Into(Float64List(3), Float64List(3))).throws<StateError>();
  });
}

/// Creates an identity-profile transform whose lifetime belongs to the test.
IccTransform _transform(IccPixelFormat source, IccPixelFormat target) {
  final IccTransform transform = IccTransform(sourceProfile: IccProfile.srgb, sourceFormat: source, destinationProfile: IccProfile.srgb, destinationFormat: target);
  addTearDown(transform.close);
  return transform;
}

/// Independently encodes the existing byte API's little-endian input contract.
Uint8List _encode(Float64List values) {
  final Uint8List bytes = Uint8List(values.lengthInBytes);
  final ByteData data = ByteData.sublistView(bytes);
  for (int index = 0; index < values.length; index++) {
    data.setFloat64(index * 8, values[index], Endian.little);
  }
  return bytes;
}
