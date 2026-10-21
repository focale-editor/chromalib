import 'dart:convert';
import 'dart:typed_data';

import 'package:chromalib/src/model/icc_exception.dart';
import 'package:chromalib/src/model/icc_pixel_format.dart';
import 'package:chromalib/src/model/icc_profile.dart';
import 'package:crypto/crypto.dart';

/// Inspects ICC v2/v4 metadata without initializing a colour engine.
///
/// Header and tag ranges are validated before reading metadata. This does not
/// promise that a colour transform can be compiled, or that a profile is an
/// appropriate working space for an application.
final class IccProfileMetadata {
  /// Profile owning the inspected, immutable payload.
  final IccProfile profile;

  /// Major ICC version, either two or four.
  final int majorVersion;

  /// Profile connection space declared by the header: XYZ or Lab.
  final IccColorSpace connectionSpace;

  /// First available description from the v2 `desc` or v4 `mluc` tag.
  final String? description;

  /// Media white from `wtpt`, in physical D50 XYZ, when present and readable.
  final List<double>? mediaWhitePoint;

  /// Media black from `bkpt`, in physical D50 XYZ, when present and readable.
  final List<double>? mediaBlackPoint;

  /// Lowercase SHA-256 of the complete declared payload, excluding trailing data.
  ///
  /// Presentation aliases do not participate in this byte-derived identity.
  late final String fingerprint = sha256.convert(bytes).toString();

  /// Owned immutable profile bytes, truncated to the declared ICC length.
  Uint8List get bytes => profile.bytes!;

  /// Copies, validates and inspects one embedded profile.
  factory IccProfileMetadata.fromBytes(Uint8List bytes) {
    final IccProfile profile = IccProfile.fromBytes(bytes);
    final Uint8List payload = profile.bytes!;
    if (payload.lengthInBytes < 132) {
      throw const IccException('An ICC tag table needs at least 132 bytes.');
    }
    final int version = payload[8];
    if (version != 2 && version != 4) {
      throw IccException('Unsupported ICC profile version $version.');
    }
    final IccColorSpace connectionSpace = switch (_signature(payload, 20)) {
      'XYZ ' => IccColorSpace.xyz,
      'Lab ' => IccColorSpace.lab,
      final String value => throw IccException('Unsupported ICC connection space "$value".'),
    };
    final ByteData data = ByteData.sublistView(payload);
    final int count = data.getUint32(128, Endian.big);
    if (count > 4096 || count > (payload.lengthInBytes - 132) ~/ 12) {
      throw const IccException('The ICC profile has an invalid tag table.');
    }
    final Map<String, Uint8List> tags = {};
    for (int index = 0; index < count; index++) {
      final int entry = 132 + index * 12;
      final int offset = data.getUint32(entry + 4, Endian.big);
      final int length = data.getUint32(entry + 8, Endian.big);
      if (offset < 128 || length < 8 || offset > payload.lengthInBytes - length) {
        throw const IccException('An ICC tag exceeds its payload.');
      }
      tags.putIfAbsent(_signature(payload, entry), () => Uint8List.sublistView(payload, offset, offset + length));
    }
    return IccProfileMetadata._(
      profile: profile,
      majorVersion: version,
      connectionSpace: connectionSpace,
      description: _description(tags['desc']),
      mediaWhitePoint: _xyz(tags['wtpt']),
      mediaBlackPoint: _xyz(tags['bkpt']),
    );
  }

  /// Retains validated metadata and its owning profile.
  IccProfileMetadata._({
    required this.profile,
    required this.majorVersion,
    required this.connectionSpace,
    required this.description,
    required this.mediaWhitePoint,
    required this.mediaBlackPoint,
  });

  /// Reads a description without allowing optional text to escape its tag.
  static String? _description(Uint8List? tag) {
    if (tag == null) {
      return null;
    }
    final ByteData data = ByteData.sublistView(tag);
    final String type = _signature(tag, 0);
    if (type == 'desc' && tag.lengthInBytes >= 13) {
      final int length = data.getUint32(8, Endian.big).clamp(0, tag.lengthInBytes - 12);
      return _nonempty(latin1.decode(Uint8List.sublistView(tag, 12, 12 + length)));
    }
    if (type == 'mluc' && tag.lengthInBytes >= 28) {
      final int count = data.getUint32(8, Endian.big);
      final int recordSize = data.getUint32(12, Endian.big);
      if (count < 1 || recordSize < 12 || count > (tag.lengthInBytes - 16) ~/ recordSize) {
        return null;
      }
      final int length = data.getUint32(20, Endian.big);
      final int offset = data.getUint32(24, Endian.big);
      if (length.isOdd || offset < 16 + count * recordSize || offset > tag.lengthInBytes - length) {
        return null;
      }
      return _nonempty(
        String.fromCharCodes([
          for (int index = 0; index < length; index += 2) data.getUint16(offset + index, Endian.big),
        ]),
      );
    }
    return null;
  }

  /// Reads the first XYZ triple from an optional metadata tag.
  static List<double>? _xyz(Uint8List? tag) {
    if (tag == null || tag.lengthInBytes < 20 || _signature(tag, 0) != 'XYZ ') {
      return null;
    }
    final ByteData data = ByteData.sublistView(tag);
    return List<double>.unmodifiable([
      for (final int offset in [8, 12, 16]) data.getInt32(offset, Endian.big) / 65536,
    ]);
  }

  /// Removes terminators and whitespace from optional profile descriptions.
  static String? _nonempty(String value) {
    final String trimmed = value.replaceAll('\u0000', '').trim();
    return trimmed.isEmpty ? null : trimmed;
  }

  /// Reads a signature at an already validated position.
  static String _signature(Uint8List bytes, int offset) => String.fromCharCodes(bytes, offset, offset + 4);
}
