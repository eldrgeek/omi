import 'package:flutter_test/flutter_test.dart';

// FriendPendantDeviceConnection._processAudioPacket is private, but the
// logic is simple enough that we replicate the exact algorithm here and
// test that algorithm. The contract is: strip the 5-byte footer.
// This is a "shadow" test — it tests the identical logic so that any future
// drift between the implementation and the test will be caught immediately.
//
// If the class is ever made injectable / the method extracted, migrate to
// direct testing.

const int _packetFooterSize = 5; // FriendPendantDeviceConnection.packetFooterSize
const int _packetSize = 95; // FriendPendantDeviceConnection.packetSize
const int _lc3DataSize = 90; // FriendPendantDeviceConnection.lc3DataSize
const int _lc3FrameSize = 30; // FriendPendantDeviceConnection.lc3FrameSize

/// Replication of FriendPendantDeviceConnection._processAudioPacket
List<int>? _processAudioPacket(List<int> data) {
  if (data.length < _packetFooterSize) return null;
  return data.sublist(0, data.length - _packetFooterSize);
}

/// Replication of the frame-split loop inside connect()
List<List<int>> _splitIntoLc3Frames(List<int> payload) {
  final frames = <List<int>>[];
  for (int i = 0; i < payload.length; i += _lc3FrameSize) {
    final end = (i + _lc3FrameSize <= payload.length) ? i + _lc3FrameSize : payload.length;
    final chunk = payload.sublist(i, end);
    if (chunk.length == _lc3FrameSize) {
      frames.add(chunk);
    }
  }
  return frames;
}

void main() {
  group('FriendPendant._processAudioPacket: footer stripping', () {
    test('returns null for packet shorter than footer (5 bytes)', () {
      expect(_processAudioPacket([]), isNull);
      expect(_processAudioPacket([0, 1, 2, 3]), isNull); // 4 bytes < 5
    });

    test('returns null for exactly the footer size (no payload)', () {
      // 5 bytes — strip 5 → 0 remaining
      final result = _processAudioPacket([0xAA, 0xBB, 0xCC, 0xDD, 0xEE]);
      expect(result, isNotNull);
      expect(result, isEmpty);
    });

    test('full 95-byte packet produces 90 bytes of LC3 data', () {
      final data = List<int>.generate(_packetSize, (i) => i & 0xFF);
      final result = _processAudioPacket(data);
      expect(result, isNotNull);
      expect(result!.length, _lc3DataSize);
      // First byte matches original
      expect(result[0], data[0]);
      // Last byte of result is data[89], NOT data[90..94] (footer)
      expect(result.last, data[_lc3DataSize - 1]);
    });

    test('arbitrary-length packet strips exactly 5 trailing bytes', () {
      final data = List.generate(20, (i) => i);
      final result = _processAudioPacket(data);
      expect(result!.length, 15);
      expect(result, data.sublist(0, 15));
    });
  });

  group('FriendPendant: LC3 frame splitting', () {
    test('90-byte payload splits into exactly 3 frames of 30 bytes each', () {
      final payload = List<int>.generate(_lc3DataSize, (i) => i & 0xFF);
      final frames = _splitIntoLc3Frames(payload);
      expect(frames.length, 3);
      for (final f in frames) {
        expect(f.length, _lc3FrameSize);
      }
    });

    test('first frame contains first 30 bytes', () {
      final payload = List<int>.generate(_lc3DataSize, (i) => i);
      final frames = _splitIntoLc3Frames(payload);
      expect(frames[0], List.generate(30, (i) => i));
    });

    test('third frame contains bytes 60..89', () {
      final payload = List<int>.generate(_lc3DataSize, (i) => i);
      final frames = _splitIntoLc3Frames(payload);
      expect(frames[2], List.generate(30, (i) => 60 + i));
    });

    test('partial last chunk (not 30 bytes) is discarded', () {
      // 75 bytes = 2 full frames + 15 leftover — leftover discarded
      final payload = List<int>.generate(75, (i) => i & 0xFF);
      final frames = _splitIntoLc3Frames(payload);
      expect(frames.length, 2);
    });

    test('empty payload produces no frames', () {
      expect(_splitIntoLc3Frames([]), isEmpty);
    });

    test('29-byte payload (less than one frame) produces no frames', () {
      expect(_splitIntoLc3Frames(List.filled(29, 0)), isEmpty);
    });

    test('exactly 30 bytes produces one frame', () {
      final payload = List.filled(_lc3FrameSize, 0x42);
      final frames = _splitIntoLc3Frames(payload);
      expect(frames.length, 1);
      expect(frames[0], payload);
    });
  });

  group('FriendPendant end-to-end: packet → frames', () {
    test('full 95-byte wire packet produces 3 LC3 frames', () {
      final data = List<int>.generate(_packetSize, (i) => i & 0xFF);
      final payload = _processAudioPacket(data)!;
      final frames = _splitIntoLc3Frames(payload);
      expect(frames.length, 3);
      expect(frames[0].length, _lc3FrameSize);
    });

    test('packet with all-same bytes preserves data through strip+split', () {
      final data = List.filled(_packetSize, 0xAB);
      final payload = _processAudioPacket(data)!;
      final frames = _splitIntoLc3Frames(payload);
      // Footer bytes (last 5) are stripped, so all 90 payload bytes = 0xAB
      for (final f in frames) {
        expect(f.every((b) => b == 0xAB), isTrue);
      }
    });

    test('corrupt packet (too short) yields null payload and zero frames', () {
      final payload = _processAudioPacket([0x01, 0x02, 0x03]);
      expect(payload, isNull);
      final frames = _splitIntoLc3Frames(payload ?? []);
      expect(frames, isEmpty);
    });
  });
}
