import 'dart:convert';
import 'dart:typed_data';

import '../models/cast_models.dart';

const String castMdnsServiceName = '_googlecast._tcp.local.';
const String castMdnsMulticastIp = '224.0.0.251';
const int castMdnsPort = 5353;

const int _dnsTypeA = 1;
const int _dnsTypePTR = 12;
const int _dnsTypeTXT = 16;
const int _dnsTypeSRV = 33;
const int _dnsClassIN = 1;
const int _dnsUnicastResponseBit = 0x8000;

const int _capVideoOut = 1 << 0;
const int _capAudioOut = 1 << 2;
const int _maxPointerHops = 32;

class CastMdnsFollowUp {
  final String? serviceInstance;
  final String? targetHost;

  const CastMdnsFollowUp({this.serviceInstance, this.targetHost});
}

class _SrvRecord {
  final String host;
  final int port;

  const _SrvRecord({required this.host, required this.port});
}

Uint8List buildCastPtrQuery({bool unicastResponse = true}) {
  final qClass = unicastResponse ? (_dnsClassIN | _dnsUnicastResponseBit) : _dnsClassIN;
  return _encodeDnsQuery([(castMdnsServiceName, _dnsTypePTR, qClass)]);
}

Uint8List buildCastFollowUpQuery({
  String? serviceInstance,
  String? targetHost,
}) {
  final questions = <(String, int, int)>[];
  const qClass = _dnsClassIN | _dnsUnicastResponseBit;
  if (serviceInstance != null && serviceInstance.trim().isNotEmpty) {
    questions.add((serviceInstance.trim(), _dnsTypeSRV, qClass));
    questions.add((serviceInstance.trim(), _dnsTypeTXT, qClass));
  }
  if (targetHost != null && targetHost.trim().isNotEmpty) {
    questions.add((targetHost.trim(), _dnsTypeA, qClass));
  }
  if (questions.isEmpty) {
    return Uint8List(0);
  }
  return _encodeDnsQuery(questions);
}

Uint8List _encodeDnsQuery(List<(String, int, int)> questions) {
  final out = BytesBuilder(copy: false);
  // 12-byte DNS header: ID=0, flags=0, QDCOUNT=questions.length, AN/NS/AR=0
  out.add([
    0, 0,
    0, 0,
    (questions.length >> 8) & 0xFF, questions.length & 0xFF,
    0, 0,
    0, 0,
    0, 0,
  ]);
  for (final q in questions) {
    _writeDnsName(out, q.$1);
    final type = q.$2;
    final cls = q.$3;
    out.add([
      (type >> 8) & 0xFF, type & 0xFF,
      (cls >> 8) & 0xFF, cls & 0xFF,
    ]);
  }
  return out.toBytes();
}

void _writeDnsName(BytesBuilder out, String rawName) {
  var name = rawName.trim();
  while (name.endsWith('.')) {
    name = name.substring(0, name.length - 1);
  }
  if (name.isEmpty) {
    out.addByte(0);
    return;
  }
  for (final label in name.split('.')) {
    if (label.isEmpty) continue;
    final bytes = utf8.encode(label);
    if (bytes.length > 63) {
      throw const FormatException('DNS label exceeds 63 bytes');
    }
    out.addByte(bytes.length);
    out.add(bytes);
  }
  out.addByte(0);
}

/// Stateful DNS-SD packet accumulator for _googlecast._tcp.local discovery.
class CastMdnsAccumulator {
  final Set<String> _ptrs = <String>{};
  final Map<String, _SrvRecord> _srvs = <String, _SrvRecord>{};
  final Map<String, Map<String, String>> _txts = <String, Map<String, String>>{};
  final Map<String, String> _ips = <String, String>{};
  final Map<String, String> _senderIps = <String, String>{};
  final Set<String> _queried = <String>{};

  List<CastMdnsFollowUp> ingestPacket(Uint8List packet, {String? senderIp}) {
    if (packet.length < 12) return const [];
    final view = ByteData.sublistView(packet);
    final qdCount = view.getUint16(4, Endian.big);
    final anCount = view.getUint16(6, Endian.big);
    final nsCount = view.getUint16(8, Endian.big);
    final arCount = view.getUint16(10, Endian.big);

    final normSender = _normalizeIpv4(senderIp);
    final packetPtrs = <String>[];
    final packetSrvs = <String>[];
    final packetHosts = <String>[];

    var offset = 12;
    try {
      for (var i = 0; i < qdCount; i++) {
        final decoded = _readDnsName(packet, offset);
        offset = decoded.$2 + 4;
        if (offset > packet.length) return const [];
      }

      offset = _parseResourceSection(
        packet,
        view,
        offset,
        anCount,
        normSender,
        packetPtrs,
        packetSrvs,
        packetHosts,
      );
      offset = _skipResourceSection(packet, view, offset, nsCount);
      _parseResourceSection(
        packet,
        view,
        offset,
        arCount,
        normSender,
        packetPtrs,
        packetSrvs,
        packetHosts,
      );
    } on FormatException {
      // Ignore malformed/truncated trailing records while preserving valid ones already parsed.
    } on RangeError {
      // Ignore truncated packets.
    }

    final followUps = <CastMdnsFollowUp>[];
    for (final svc in packetPtrs) {
      if (!_srvs.containsKey(svc) || !_txts.containsKey(svc)) {
        final key = 'svc:$svc';
        if (_queried.add(key)) {
          followUps.add(CastMdnsFollowUp(serviceInstance: svc));
        }
      }
    }
    for (final svc in packetSrvs) {
      final srv = _srvs[svc];
      if (srv != null && srv.host.isNotEmpty && !_ips.containsKey(srv.host)) {
        final key = 'host:${srv.host}';
        if (_queried.add(key)) {
          followUps.add(CastMdnsFollowUp(targetHost: srv.host));
        }
      }
    }
    for (final host in packetHosts) {
      if (host.isNotEmpty && !_ips.containsKey(host)) {
        final key = 'host:$host';
        if (_queried.add(key)) {
          followUps.add(CastMdnsFollowUp(targetHost: host));
        }
      }
    }
    return followUps;
  }

  int _skipResourceSection(
    Uint8List packet,
    ByteData view,
    int startOffset,
    int count,
  ) {
    var offset = startOffset;
    for (var i = 0; i < count; i++) {
      if (offset >= packet.length) return offset;
      final decoded = _readDnsName(packet, offset);
      offset = decoded.$2;
      if (offset + 10 > packet.length) return packet.length;
      final rdLength = view.getUint16(offset + 8, Endian.big);
      offset += 10 + rdLength;
      if (offset > packet.length) return packet.length;
    }
    return offset;
  }

  int _parseResourceSection(
    Uint8List packet,
    ByteData view,
    int startOffset,
    int count,
    String? normSender,
    List<String> packetPtrs,
    List<String> packetSrvs,
    List<String> packetHosts,
  ) {
    var offset = startOffset;
    for (var i = 0; i < count; i++) {
      if (offset >= packet.length) return offset;
      final decodedName = _readDnsName(packet, offset);
      final name = _normalizeDnsName(decodedName.$1);
      offset = decodedName.$2;
      if (offset + 10 > packet.length) return packet.length;

      final type = view.getUint16(offset, Endian.big);
      final rdLength = view.getUint16(offset + 8, Endian.big);
      final rdataStart = offset + 10;
      final rdataEnd = rdataStart + rdLength;
      if (rdataEnd > packet.length) return packet.length;

      switch (type) {
        case _dnsTypePTR:
          final ptrDecoded = _readDnsName(packet, rdataStart);
          final target = _normalizeDnsName(ptrDecoded.$1);
          if (name.contains('_googlecast._tcp') && target.isNotEmpty) {
            _ptrs.add(target);
            packetPtrs.add(target);
            if (normSender != null) {
              _senderIps[target] = normSender;
            }
          }
          break;
        case _dnsTypeSRV:
          if (rdLength >= 6) {
            final port = view.getUint16(rdataStart + 4, Endian.big);
            final targetDecoded = _readDnsName(packet, rdataStart + 6);
            final host = _normalizeDnsName(targetDecoded.$1);
            _srvs[name] = _SrvRecord(host: host, port: port);
            if (name.contains('_googlecast._tcp')) {
              packetSrvs.add(name);
              if (host.isNotEmpty) {
                packetHosts.add(host);
              }
              if (normSender != null) {
                _senderIps[name] = normSender;
                if (host.isNotEmpty) {
                  _senderIps[host] = normSender;
                }
              }
            }
          }
          break;
        case _dnsTypeTXT:
          final kv = _txts.putIfAbsent(name, () => <String, String>{});
          var txtPos = rdataStart;
          while (txtPos < rdataEnd) {
            final len = packet[txtPos++];
            if (txtPos + len > rdataEnd) break;
            final entry = utf8.decode(
              Uint8List.sublistView(packet, txtPos, txtPos + len),
              allowMalformed: true,
            );
            txtPos += len;
            final eqIdx = entry.indexOf('=');
            if (eqIdx > 0) {
              kv[entry.substring(0, eqIdx)] = entry.substring(eqIdx + 1);
            }
          }
          if (name.contains('_googlecast._tcp') && normSender != null) {
            _senderIps[name] = normSender;
          }
          break;
        case _dnsTypeA:
          if (rdLength == 4) {
            final b0 = packet[rdataStart];
            final b1 = packet[rdataStart + 1];
            final b2 = packet[rdataStart + 2];
            final b3 = packet[rdataStart + 3];
            _recordIpv4(name, b0, b1, b2, b3);
          }
          break;
      }

      offset = rdataEnd;
    }
    return offset;
  }

  void _recordIpv4(String host, int b0, int b1, int b2, int b3) {
    // Skip 0.0.0.0 and multicast 224.0.0.0/4.
    if ((b0 == 0 && b1 == 0 && b2 == 0 && b3 == 0) || (b0 >= 224 && b0 <= 239)) {
      return;
    }
    final ipStr = '$b0.$b1.$b2.$b3';
    final existing = _ips[host];
    if (existing == null || existing.isEmpty) {
      _ips[host] = ipStr;
      return;
    }
    final isNewLinkLocal = b0 == 169 && b1 == 254;
    final isExistingLinkLocal = existing.startsWith('169.254.');
    if (isExistingLinkLocal && !isNewLinkLocal) {
      _ips[host] = ipStr;
    }
  }

  List<CastDevice> buildDevices() {
    final byId = <String, CastDevice>{};
    for (final entry in _srvs.entries) {
      final svcName = entry.key;
      if (!svcName.contains('_googlecast._tcp')) continue;
      final srv = entry.value;
      var ip = _ips[srv.host];
      if (ip == null || ip.isEmpty) {
        ip = _senderIps[svcName];
      }
      if ((ip == null || ip.isEmpty) && srv.host.isNotEmpty) {
        ip = _senderIps[srv.host];
      }
      if (ip == null || ip.isEmpty) continue;

      final port = srv.port > 0 ? srv.port : 8009;
      final kv = _txts[svcName] ?? const <String, String>{};
      final rawId = kv['id']?.trim() ?? '';
      final id = rawId.isNotEmpty ? rawId : '$ip:$port';
      final rawFriendly = kv['fn']?.trim() ?? '';
      final friendly = rawFriendly.isNotEmpty ? rawFriendly : svcName;
      final model = kv['md']?.trim() ?? '';
      final (hasVideo, hasAudio) = parseCastCapabilities(kv['ca']);

      byId[id] = CastDevice(
        id: id,
        name: friendly,
        model: model,
        host: ip,
        port: port,
        hasVideo: hasVideo,
        hasAudio: hasAudio,
        isLocal: true,
      );
    }

    final devices = byId.values.toList();
    devices.sort((a, b) {
      final cmp = a.name.compareTo(b.name);
      return cmp != 0 ? cmp : a.id.compareTo(b.id);
    });
    return devices;
  }
}

(bool, bool) parseCastCapabilities(String? raw) {
  if (raw == null || raw.trim().isEmpty) {
    return (false, true);
  }
  final val = int.tryParse(raw.trim());
  if (val == null) {
    return (false, true);
  }
  final hasVideo = (val & _capVideoOut) != 0;
  final hasAudio = (val & _capAudioOut) != 0 || hasVideo;
  return (hasVideo, hasAudio);
}

(String, int) _readDnsName(Uint8List packet, int startOffset) {
  final labels = <String>[];
  var offset = startOffset;
  var nextOffset = startOffset;
  var jumped = false;
  var hops = 0;

  while (true) {
    if (offset >= packet.length) {
      throw const FormatException('Truncated DNS name');
    }
    final len = packet[offset];
    if (len == 0) {
      if (!jumped) {
        nextOffset = offset + 1;
      }
      break;
    }
    if ((len & 0xC0) == 0xC0) {
      if (offset + 1 >= packet.length) {
        throw const FormatException('Truncated DNS compression pointer');
      }
      if (++hops > _maxPointerHops) {
        throw const FormatException('DNS compression pointer loop exceeded max hops');
      }
      final ptr = ((len & 0x3F) << 8) | packet[offset + 1];
      if (ptr >= packet.length) {
        throw const FormatException('Out-of-bounds DNS compression pointer');
      }
      if (!jumped) {
        nextOffset = offset + 2;
        jumped = true;
      }
      offset = ptr;
      continue;
    }
    if ((len & 0xC0) != 0) {
      throw const FormatException('Invalid DNS label length flags');
    }
    offset++;
    if (offset + len > packet.length) {
      throw const FormatException('Truncated DNS label');
    }
    labels.add(
      utf8.decode(
        Uint8List.sublistView(packet, offset, offset + len),
        allowMalformed: true,
      ),
    );
    offset += len;
    if (!jumped) {
      nextOffset = offset;
    }
  }

  return (labels.join('.'), nextOffset);
}

String _normalizeDnsName(String raw) {
  var s = raw.trim().toLowerCase();
  while (s.endsWith('.')) {
    s = s.substring(0, s.length - 1);
  }
  return s;
}

String? _normalizeIpv4(String? raw) {
  if (raw == null || raw.trim().isEmpty) return null;
  final parts = raw.trim().split('.');
  if (parts.length != 4) return null;
  final octets = <int>[];
  for (final p in parts) {
    final v = int.tryParse(p);
    if (v == null || v < 0 || v > 255) return null;
    octets.add(v);
  }
  if ((octets[0] == 0 && octets[1] == 0 && octets[2] == 0 && octets[3] == 0) ||
      (octets[0] >= 224 && octets[0] <= 239)) {
    return null;
  }
  return octets.join('.');
}
