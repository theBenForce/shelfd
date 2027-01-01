import 'dart:convert';
import 'dart:typed_data';

const int castMaxPacketSize = 64 * 1024;
const int castMaxIncomingPacketSize = 512 * 1024;
const int castProtocolVersionV2 = 0;
const int castPayloadTypeString = 0;
const int castPayloadTypeBinary = 1;

/// Matches Chromium's extensions.api.cast_channel.CastMessage protobuf schema.
class CastWireMessage {
  final int protocolVersion;
  final String sourceId;
  final String destinationId;
  final String namespace;
  final int payloadType;
  final String payloadUtf8;
  final Uint8List payloadBinary;

  CastWireMessage({
    this.protocolVersion = castProtocolVersionV2,
    required this.sourceId,
    required this.destinationId,
    required this.namespace,
    this.payloadType = castPayloadTypeString,
    this.payloadUtf8 = '',
    Uint8List? payloadBinary,
  }) : payloadBinary = payloadBinary ?? Uint8List(0);
}

Uint8List encodeCastMessage(CastWireMessage msg) {
  if (msg.sourceId.isEmpty ||
      msg.destinationId.isEmpty ||
      msg.namespace.isEmpty) {
    throw const FormatException(
      'sourceId, destinationId, and namespace are required',
    );
  }

  final out = BytesBuilder(copy: false);
  _writeVarintField(out, 1, msg.protocolVersion);
  _writeBytesField(out, 2, utf8.encode(msg.sourceId));
  _writeBytesField(out, 3, utf8.encode(msg.destinationId));
  _writeBytesField(out, 4, utf8.encode(msg.namespace));
  _writeVarintField(out, 5, msg.payloadType);
  if (msg.payloadType == castPayloadTypeString) {
    _writeBytesField(out, 6, utf8.encode(msg.payloadUtf8));
  } else {
    _writeBytesField(out, 7, msg.payloadBinary);
  }

  final bytes = out.toBytes();
  if (bytes.length > castMaxPacketSize) {
    throw FormatException(
      'Cast packet size ${bytes.length} exceeds $castMaxPacketSize byte limit',
    );
  }
  return bytes;
}

CastWireMessage decodeCastMessage(Uint8List data) {
  if (data.length > castMaxIncomingPacketSize) {
    throw FormatException(
      'Cast packet size ${data.length} exceeds $castMaxIncomingPacketSize byte limit',
    );
  }

  var protocolVersion = castProtocolVersionV2;
  var sourceId = '';
  var destinationId = '';
  var namespace = '';
  var payloadType = castPayloadTypeString;
  var payloadUtf8 = '';
  Uint8List payloadBinary = Uint8List(0);

  var pos = 0;
  while (pos < data.length) {
    final tagResult = _readVarint(data, pos);
    final tag = tagResult.$1;
    pos = tagResult.$2;

    final fieldNum = tag >> 3;
    final wireType = tag & 0x7;

    switch (wireType) {
      case 0: // varint
        final valResult = _readVarint(data, pos);
        final val = valResult.$1;
        pos = valResult.$2;
        if (val < 0 || val > 0xFFFFFFFF) {
          throw FormatException('Varint overflow for field $fieldNum');
        }
        if (fieldNum == 1) {
          protocolVersion = val;
        } else if (fieldNum == 5) {
          payloadType = val;
        }
        break;
      case 1: // 64-bit
        if (8 > data.length - pos) {
          throw FormatException('Truncated 64-bit field $fieldNum');
        }
        pos += 8;
        break;
      case 2: // length-delimited
        final lenResult = _readVarint(data, pos);
        final length = lenResult.$1;
        pos = lenResult.$2;
        if (length < 0 || length > data.length - pos) {
          throw FormatException('Truncated bytes for field $fieldNum');
        }
        final raw = Uint8List.sublistView(data, pos, pos + length);
        pos += length;
        switch (fieldNum) {
          case 2:
            sourceId = utf8.decode(raw);
            break;
          case 3:
            destinationId = utf8.decode(raw);
            break;
          case 4:
            namespace = utf8.decode(raw);
            break;
          case 6:
            payloadUtf8 = utf8.decode(raw);
            break;
          case 7:
            payloadBinary = Uint8List.fromList(raw);
            break;
        }
        break;
      case 5: // 32-bit
        if (4 > data.length - pos) {
          throw FormatException('Truncated 32-bit field $fieldNum');
        }
        pos += 4;
        break;
      default:
        throw FormatException(
          'Unsupported protobuf wire type $wireType on field $fieldNum',
        );
    }
  }

  return CastWireMessage(
    protocolVersion: protocolVersion,
    sourceId: sourceId,
    destinationId: destinationId,
    namespace: namespace,
    payloadType: payloadType,
    payloadUtf8: payloadUtf8,
    payloadBinary: payloadBinary,
  );
}

Uint8List encodeCastFrame(CastWireMessage msg) {
  final payload = encodeCastMessage(msg);
  final frame = Uint8List(4 + payload.length);
  final view = ByteData.sublistView(frame);
  view.setUint32(0, payload.length, Endian.big);
  frame.setRange(4, frame.length, payload);
  return frame;
}

/// Buffers arbitrary TCP/TLS stream chunks and extracts length-prefixed frames.
class CastFrameChunkReader {
  final BytesBuilder _buffer = BytesBuilder(copy: false);

  List<CastWireMessage> addChunk(Uint8List chunk) {
    if (chunk.isNotEmpty) {
      _buffer.add(chunk);
    }
    final frames = <CastWireMessage>[];
    var data = _buffer.toBytes();
    var offset = 0;

    while (data.length - offset >= 4) {
      final view = ByteData.sublistView(data, offset, offset + 4);
      final size = view.getUint32(0, Endian.big);
      if (size == 0 || size > castMaxIncomingPacketSize) {
        throw FormatException('Invalid cast frame length $size');
      }
      if (data.length - offset - 4 < size) {
        break;
      }
      final payload = Uint8List.sublistView(
        data,
        offset + 4,
        offset + 4 + size,
      );
      frames.add(decodeCastMessage(payload));
      offset += 4 + size;
    }

    if (offset > 0) {
      _buffer.clear();
      if (offset < data.length) {
        _buffer.add(Uint8List.sublistView(data, offset));
      }
    }
    return frames;
  }
}

void _writeVarintField(BytesBuilder out, int fieldNum, int value) {
  _writeVarint(out, (fieldNum << 3) | 0);
  _writeVarint(out, value);
}

void _writeBytesField(BytesBuilder out, int fieldNum, List<int> bytes) {
  _writeVarint(out, (fieldNum << 3) | 2);
  _writeVarint(out, bytes.length);
  out.add(bytes);
}

void _writeVarint(BytesBuilder out, int value) {
  var v = value;
  while (v >= 0x80) {
    out.addByte((v & 0x7F) | 0x80);
    v = v >> 7;
  }
  out.addByte(v & 0x7F);
}

(int, int) _readVarint(Uint8List data, int start) {
  var result = 0;
  var shift = 0;
  var pos = start;
  while (pos < data.length) {
    final byte = data[pos++];
    result |= (byte & 0x7F) << shift;
    if ((byte & 0x80) == 0) {
      return (result, pos);
    }
    shift += 7;
    if (shift > 63) {
      throw const FormatException('Protobuf varint too long');
    }
  }
  throw const FormatException('Truncated protobuf varint');
}
