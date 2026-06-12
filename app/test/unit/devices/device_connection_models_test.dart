import 'package:flutter_test/flutter_test.dart';

import 'package:omi/services/devices/device_connection.dart';
import 'package:omi/services/devices/ring_protocol.dart';

void main() {
  group('RingStatus', () {
    test('isRtcValid is true when rtcValid != 0', () {
      final s = RingStatus(usedBytes: 0, unreadPackets: 0, freeBytes: 0, rtcValid: 1);
      expect(s.isRtcValid, isTrue);
    });

    test('isRtcValid is false when rtcValid == 0', () {
      final s = RingStatus(usedBytes: 0, unreadPackets: 0, freeBytes: 0, rtcValid: 0);
      expect(s.isRtcValid, isFalse);
    });

    test('isRtcValid is true for rtcValid values > 1', () {
      final s = RingStatus(usedBytes: 0, unreadPackets: 0, freeBytes: 0, rtcValid: 42);
      expect(s.isRtcValid, isTrue);
    });

    test('toString contains key field values', () {
      final s = RingStatus(usedBytes: 100, unreadPackets: 5, freeBytes: 200, rtcValid: 1);
      final str = s.toString();
      expect(str, contains('100'));
      expect(str, contains('5'));
      expect(str, contains('200'));
    });
  });

  group('RingInfo', () {
    test('unreadPackets = writeSeq - readSeq', () {
      final info = RingInfo(
        readSeq: 10,
        writeSeq: 25,
        capacityPackets: 100,
        droppedPackets: 0,
        packetSize: 444,
      );
      expect(info.unreadPackets, 15);
    });

    test('unreadPackets is 0 when read == write (fully consumed)', () {
      final info = RingInfo(
        readSeq: 99,
        writeSeq: 99,
        capacityPackets: 100,
        droppedPackets: 0,
        packetSize: 444,
      );
      expect(info.unreadPackets, 0);
    });

    test('toString contains key identifiers', () {
      final info = RingInfo(
        readSeq: 1000,
        writeSeq: 1500,
        capacityPackets: 4096,
        droppedPackets: 7,
        packetSize: 444,
      );
      final str = info.toString();
      expect(str, contains('1000'));
      expect(str, contains('1500'));
      expect(str, contains('444'));
    });
  });

  group('StorageStatus', () {
    test('stores all fields correctly', () {
      final s = StorageStatus(
        totalUsedBytes: 50000,
        fileCount: 3,
        freeBytes: 10000,
        statusFlags: 0,
      );
      expect(s.totalUsedBytes, 50000);
      expect(s.fileCount, 3);
      expect(s.freeBytes, 10000);
      expect(s.statusFlags, 0);
    });

    test('toString contains counts', () {
      final s = StorageStatus(totalUsedBytes: 1024, fileCount: 2, freeBytes: 512, statusFlags: 0);
      final str = s.toString();
      expect(str, contains('2'));
      expect(str, contains('1024'));
    });
  });

  group('StorageFileInfo', () {
    test('stores index, timestamp, sizeBytes', () {
      final f = StorageFileInfo(index: 0, timestamp: 0x6824B5C0, sizeBytes: 4096);
      expect(f.index, 0);
      expect(f.timestamp, 0x6824B5C0);
      expect(f.sizeBytes, 4096);
    });

    test('toString contains size', () {
      final f = StorageFileInfo(index: 1, timestamp: 100, sizeBytes: 8192);
      expect(f.toString(), contains('8192'));
    });
  });

  group('DoneNotification', () {
    test('status == 0 means isOk = true', () {
      const n = DoneNotification(status: 0, nextSeq: 42);
      expect(n.isOk, isTrue);
      expect(n.nextSeq, 42);
    });

    test('non-zero status means isOk = false', () {
      const n = DoneNotification(status: 1, nextSeq: 0);
      expect(n.isOk, isFalse);
    });
  });

  group('ReadBeginNotification', () {
    test('stores transferStartSeq and packetCount', () {
      const n = ReadBeginNotification(transferStartSeq: 999, packetCount: 50);
      expect(n.transferStartSeq, 999);
      expect(n.packetCount, 50);
    });
  });
}
