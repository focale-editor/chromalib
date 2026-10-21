import 'dart:typed_data';

import 'package:chromalib/src/backend/backend.dart' as backend;
import 'package:chromalib/src/backend/transform_backend.dart';
import 'package:chromalib/src/model/icc_pixel_format.dart';
import 'package:chromalib/src/model/icc_profile.dart';
import 'package:chromalib/src/model/icc_transform_options.dart';

/// A reusable conversion between two profiles and pixel layouts.
///
/// Identical profiles use an exact layout conversion; other pairs compile a
/// Little CMS colour pipeline. Call [close] when the transform is no longer
/// needed. Native platforms also retain a finalizer as a safety net for
/// abandoned instances.
final class IccTransform {
  /// Source profile interpreted by this transform.
  final IccProfile sourceProfile;

  /// Interleaved source pixel representation.
  final IccPixelFormat sourceFormat;

  /// Destination profile produced by this transform.
  final IccProfile destinationProfile;

  /// Interleaved destination pixel representation.
  final IccPixelFormat destinationFormat;

  /// Rendering options compiled into this transform.
  final IccTransformOptions options;

  /// Platform resource that owns the compiled transform.
  final TransformBackend _backend;

  /// Whether [close] has released the platform resource.
  bool _closed = false;

  /// Creates a reusable colour or exact layout transform.
  factory IccTransform({
    required IccProfile sourceProfile,
    required IccPixelFormat sourceFormat,
    required IccProfile destinationProfile,
    required IccPixelFormat destinationFormat,
    IccTransformOptions options = const IccTransformOptions(),
  }) {
    if (sourceProfile.colorSpace != sourceFormat.colorSpace) {
      throw ArgumentError.value(
        sourceFormat,
        'sourceFormat',
        'The pixel colour space must match the source profile.',
      );
    }
    if (destinationProfile.colorSpace != destinationFormat.colorSpace) {
      throw ArgumentError.value(
        destinationFormat,
        'destinationFormat',
        'The pixel colour space must match the destination profile.',
      );
    }
    if (sourceFormat.hasAlpha != destinationFormat.hasAlpha) {
      throw ArgumentError(
        'Source and destination formats must either both contain alpha or both omit it.',
      );
    }
    return IccTransform._(
      sourceProfile: sourceProfile,
      sourceFormat: sourceFormat,
      destinationProfile: destinationProfile,
      destinationFormat: destinationFormat,
      options: options,
      backend: backend.createTransformBackend(
        sourceProfile: sourceProfile,
        sourceFormat: sourceFormat,
        destinationProfile: destinationProfile,
        destinationFormat: destinationFormat,
        options: options,
      ),
    );
  }

  /// Stores one successfully compiled platform transform.
  IccTransform._({
    required this.sourceProfile,
    required this.sourceFormat,
    required this.destinationProfile,
    required this.destinationFormat,
    required this.options,
    required this._backend,
  });

  /// Converts every complete pixel from [input] into a new owned buffer.
  Uint8List convert(Uint8List input) {
    _checkInput(input);
    final Uint8List output = Uint8List(_outputLengthFor(input));
    if (output.isNotEmpty) {
      _backend.convertInto(input, output);
    }
    return output;
  }

  /// Converts every complete pixel from [input] into the caller-owned [output].
  ///
  /// [output] must hold exactly the destination bytes for the input pixels and
  /// must not share memory with [input]. Reusing one output buffer avoids an
  /// allocation for every converted frame, tile, or row.
  void convertInto(Uint8List input, Uint8List output) {
    _checkInput(input);
    final int outputLength = _outputLengthFor(input);
    if (output.lengthInBytes != outputLength) {
      throw ArgumentError.value(
        output.lengthInBytes,
        'output',
        'The output must contain exactly $outputLength bytes for the input pixels.',
      );
    }
    if (_overlaps(input, output)) {
      throw ArgumentError.value(
        output,
        'output',
        'The output buffer must not overlap the input buffer.',
      );
    }
    if (outputLength != 0) {
      _backend.convertInto(input, output);
    }
  }

  /// Converts little-endian pixel bytes into an owned typed floating buffer.
  ///
  /// The destination format must use [IccSampleType.float64]. Its channel and
  /// alpha layout is unchanged. Storage precision does not increase Little
  /// CMS's single-precision colour calculations.
  Float64List convertToFloat64(Uint8List input) {
    _requireFloat64(destinationFormat);
    return _decodeFloat64(convert(input));
  }

  /// Converts typed floating samples into owned destination pixel bytes.
  ///
  /// The source format must use [IccSampleType.float64]. Input views are
  /// borrowed on little-endian hosts and never modified.
  Uint8List convertFromFloat64(Float64List input) {
    _requireFloat64(sourceFormat);
    return convert(_encodeFloat64(input));
  }

  /// Converts between two float64 layouts, returning owned typed samples.
  ///
  /// Both formats must use [IccSampleType.float64]; their channel counts and
  /// alpha layouts determine the input and output component counts.
  Float64List convertFloat64(Float64List input) {
    _requireFloat64(sourceFormat);
    return convertToFloat64(_encodeFloat64(input));
  }

  /// Converts float64 samples into a caller-owned typed destination.
  ///
  /// Both formats must use [IccSampleType.float64]. The buffers must not
  /// overlap, and [output] must hold exactly the destination component count.
  /// Endianness is adapted internally without changing the byte-based API.
  void convertFloat64Into(Float64List input, Float64List output) {
    _requireFloat64(sourceFormat);
    _requireFloat64(destinationFormat);
    if (_overlaps(input, output)) {
      throw ArgumentError('The output buffer must not overlap the input buffer.');
    }
    final Uint8List destination = _encodeFloat64(output);
    convertInto(_encodeFloat64(input), destination);
    if (Endian.host != Endian.little) {
      output.setAll(0, _decodeFloat64(destination));
    }
  }

  /// Rejects a typed adapter that disagrees with the configured pixel layout.
  static void _requireFloat64(IccPixelFormat format) {
    if (format.sampleType != IccSampleType.float64) {
      throw StateError('The typed floating adapter requires a float64 pixel format.');
    }
  }

  /// Borrows typed samples as bytes, copying only on a big-endian host.
  static Uint8List _encodeFloat64(Float64List values) {
    if (Endian.host == Endian.little) {
      return Uint8List.view(values.buffer, values.offsetInBytes, values.lengthInBytes);
    }
    final Uint8List bytes = Uint8List(values.lengthInBytes);
    final ByteData data = ByteData.sublistView(bytes);
    for (int index = 0; index < values.length; index++) {
      data.setFloat64(index * 8, values[index], Endian.little);
    }
    return bytes;
  }

  /// Adopts owned little-endian bytes when endian and alignment permit.
  static Float64List _decodeFloat64(Uint8List bytes) {
    if (Endian.host == Endian.little && bytes.offsetInBytes % 8 == 0) {
      return Float64List.view(bytes.buffer, bytes.offsetInBytes, bytes.lengthInBytes ~/ 8);
    }
    final Float64List values = Float64List(bytes.lengthInBytes ~/ 8);
    final ByteData data = ByteData.sublistView(bytes);
    for (int index = 0; index < values.length; index++) {
      values[index] = data.getFloat64(index * 8, Endian.little);
    }
    return values;
  }

  /// Releases the compiled transform.
  void close() {
    if (_closed) {
      return;
    }
    _closed = true;
    _backend.close();
  }

  /// Rejects use after [close] and inputs with a partial trailing pixel.
  void _checkInput(Uint8List input) {
    if (_closed) {
      throw StateError('The ICC transform is closed.');
    }
    if (input.lengthInBytes % sourceFormat.bytesPerPixel != 0) {
      throw ArgumentError.value(
        input.lengthInBytes,
        'input',
        'The input does not contain complete source pixels.',
      );
    }
  }

  /// Destination bytes required by the complete pixels in [input].
  int _outputLengthFor(Uint8List input) => input.lengthInBytes ~/ sourceFormat.bytesPerPixel * destinationFormat.bytesPerPixel;

  /// Whether two views address overlapping bytes of the same buffer.
  static bool _overlaps(TypedData first, TypedData second) =>
      first.buffer == second.buffer && first.offsetInBytes < second.offsetInBytes + second.lengthInBytes && second.offsetInBytes < first.offsetInBytes + first.lengthInBytes;
}

/// Converts one buffer with a transform that is released before returning.
Uint8List transformPixels(
  Uint8List input, {
  required IccProfile sourceProfile,
  required IccPixelFormat sourceFormat,
  required IccProfile destinationProfile,
  required IccPixelFormat destinationFormat,
  IccTransformOptions options = const IccTransformOptions(),
}) {
  final IccTransform transform = IccTransform(
    sourceProfile: sourceProfile,
    sourceFormat: sourceFormat,
    destinationProfile: destinationProfile,
    destinationFormat: destinationFormat,
    options: options,
  );
  try {
    return transform.convert(input);
  } finally {
    transform.close();
  }
}
