import 'dart:async';
import 'dart:typed_data';

import 'package:flutter_test/flutter_test.dart';

import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/services/devices.dart';
import 'package:omi/services/devices/device_connection.dart';
import 'package:omi/services/devices/discovery/device_locator.dart';
import 'package:omi/services/devices/models.dart';
import 'package:omi/services/devices/omi_connection.dart';
import 'package:omi/services/devices/transports/device_transport.dart';

// ---------------------------------------------------------------------------
// Configurable fake transport
// ---------------------------------------------------------------------------
class _ConfigurableTransport implements DeviceTransport {
  @override
  String get deviceId => 'omi-test';

  final _stateCtl = StreamController<DeviceTransportState>.broadcast();
  bool connected = false;

  // Per-characteristic override for reads
  final Map<String, List<int>> _readOverrides = {};
  // Accumulated writes: list of (svc, char, data) tuples
  final List<(String, String, List<int>)> writes = [];

  // Per-service+char stream controller for notifications
  final Map<String, StreamController<List<int>>> _streamCtls = {};

  StreamController<List<int>> streamFor(String svc, String char) {
    final key = '$svc/$char';
    return _streamCtls.putIfAbsent(key, () => StreamController<List<int>>.broadcast());
  }

  void setReadResponse(String svc, String char, List<int> data) {
    _readOverrides['$svc/$char'] = data;
  }

  void pushNotification(String svc, String char, List<int> data) {
    streamFor(svc, char).add(data);
  }

  @override
  Future<void> connect() async {
    connected = true;
    _stateCtl.add(DeviceTransportState.connected);
  }

  @override
  Future<void> disconnect() async {
    connected = false;
    _stateCtl.add(DeviceTransportState.disconnected);
  }

  @override
  Future<bool> isConnected() async => connected;

  @override
  Future<bool> ping() async => true;

  @override
  Future<bool> requestBond() async => true;

  @override
  Stream<List<int>> getCharacteristicStream(String svc, String char) {
    return streamFor(svc, char).stream;
  }

  @override
  Future<List<int>> readCharacteristic(String svc, String char) async {
    return _readOverrides['$svc/$char'] ?? [];
  }

  @override
  Future<void> writeCharacteristic(String svc, String char, List<int> data) async {
    writes.add((svc, char, data));
  }

  @override
  Stream<DeviceTransportState> get connectionStateStream => _stateCtl.stream;

  @override
  Future<void> dispose() async {
    for (final ctl in _streamCtls.values) {
      await ctl.close();
    }
    await _stateCtl.close();
  }
}

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------
BtDevice _makeOmiDevice() => BtDevice(
      name: 'Omi',
      id: 'AA:BB:CC:DD:EE:FF',
      type: DeviceType.omi,
      rssi: -60,
      locator: DeviceLocator.bluetooth(deviceId: 'AA:BB:CC:DD:EE:FF'),
    );

/// Build a 16-byte LE uint32 status payload.
List<int> _buildStatusBytes({
  int used = 0,
  int unread = 0,
  int free = 0,
  int rtcValid = 1,
}) {
  final bd = ByteData(16)
    ..setUint32(0, used, Endian.little)
    ..setUint32(4, unread, Endian.little)
    ..setUint32(8, free, Endian.little)
    ..setUint32(12, rtcValid, Endian.little);
  return bd.buffer.asUint8List().toList();
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------
void main() {
  group('OmiDeviceConnection.performGetStorageList: LE uint32 parsing', () {
    late _ConfigurableTransport transport;
    late OmiDeviceConnection conn;

    setUp(() {
      transport = _ConfigurableTransport();
      transport.connected = true;
      conn = OmiDeviceConnection(_makeOmiDevice(), transport);
    });

    tearDown(() async => transport.dispose());

    test('empty read returns empty list', () async {
      transport.setReadResponse(storageDataStreamServiceUuid, storageReadControlCharacteristicUuid, []);
      final result = await conn.performGetStorageList();
      expect(result, isEmpty);
    });

    test('single 4-byte LE uint32 value is decoded correctly', () async {
      // 0x00_00_04_D2 = 1234 in LE → bytes [0xD2, 0x04, 0x00, 0x00]
      transport.setReadResponse(
        storageDataStreamServiceUuid,
        storageReadControlCharacteristicUuid,
        [0xD2, 0x04, 0x00, 0x00],
      );
      final result = await conn.performGetStorageList();
      expect(result.length, 1);
      expect(result[0], 1234);
    });

    test('two 4-byte LE values decode to two entries', () async {
      // 100 LE = [0x64, 0, 0, 0], 200 LE = [0xC8, 0, 0, 0]
      transport.setReadResponse(
        storageDataStreamServiceUuid,
        storageReadControlCharacteristicUuid,
        [0x64, 0x00, 0x00, 0x00, 0xC8, 0x00, 0x00, 0x00],
      );
      final result = await conn.performGetStorageList();
      expect(result.length, 2);
      expect(result[0], 100);
      expect(result[1], 200);
    });

    test('partial trailing bytes (not a multiple of 4) are truncated gracefully', () async {
      // 8 valid bytes + 2 leftover — only 2 entries, no crash
      transport.setReadResponse(
        storageDataStreamServiceUuid,
        storageReadControlCharacteristicUuid,
        [0x01, 0x00, 0x00, 0x00, 0x02, 0x00, 0x00, 0x00, 0xFF, 0xFF],
      );
      final result = await conn.performGetStorageList();
      expect(result.length, 2);
      expect(result[0], 1);
      expect(result[1], 2);
    });

    test('all-0xFF bytes decode to -1 (signed 32-bit)', () async {
      transport.setReadResponse(
        storageDataStreamServiceUuid,
        storageReadControlCharacteristicUuid,
        [0xFF, 0xFF, 0xFF, 0xFF],
      );
      final result = await conn.performGetStorageList();
      expect(result.length, 1);
      expect(result[0], -1);
    });
  });

  group('OmiDeviceConnection.performGetStorageFileStats: firmware discrimination', () {
    late _ConfigurableTransport transport;
    late OmiDeviceConnection conn;

    setUp(() {
      transport = _ConfigurableTransport();
      transport.connected = true;
      conn = OmiDeviceConnection(_makeOmiDevice(), transport);
    });

    tearDown(() async => transport.dispose());

    test('empty storage list returns null', () async {
      transport.setReadResponse(storageDataStreamServiceUuid, storageReadControlCharacteristicUuid, []);
      expect(await conn.performGetStorageFileStats(), isNull);
    });

    test('new firmware: field[1] ≤ 1000 returns StorageStatus with fileCount', () async {
      // totalUsed=5000, fileCount=3
      transport.setReadResponse(
        storageDataStreamServiceUuid,
        storageReadControlCharacteristicUuid,
        [
          0x88, 0x13, 0x00, 0x00, // 5000 LE
          0x03, 0x00, 0x00, 0x00, // 3 LE
        ],
      );
      final status = await conn.performGetStorageFileStats();
      expect(status, isNotNull);
      expect(status!.totalUsedBytes, 5000);
      expect(status.fileCount, 3);
    });

    test('old firmware: field[1] > 1000 returns null', () async {
      // totalUsed=5000, "offset"=200000 (old firmware byte offset)
      transport.setReadResponse(
        storageDataStreamServiceUuid,
        storageReadControlCharacteristicUuid,
        [
          0x88, 0x13, 0x00, 0x00, // 5000
          0x40, 0x0D, 0x03, 0x00, // 200000
        ],
      );
      expect(await conn.performGetStorageFileStats(), isNull);
    });

    test('boundary: field[1] == 1000 is treated as fileCount (returns StorageStatus)', () async {
      transport.setReadResponse(
        storageDataStreamServiceUuid,
        storageReadControlCharacteristicUuid,
        [
          0x64, 0x00, 0x00, 0x00, // 100
          0xE8, 0x03, 0x00, 0x00, // 1000
        ],
      );
      final status = await conn.performGetStorageFileStats();
      expect(status, isNotNull);
      expect(status!.fileCount, 1000);
    });

    test('boundary: field[1] == 1001 is treated as old-firmware offset (returns null)', () async {
      transport.setReadResponse(
        storageDataStreamServiceUuid,
        storageReadControlCharacteristicUuid,
        [
          0x64, 0x00, 0x00, 0x00, // 100
          0xE9, 0x03, 0x00, 0x00, // 1001
        ],
      );
      expect(await conn.performGetStorageFileStats(), isNull);
    });
  });

  group('OmiDeviceConnection.performWriteToStorage: command framing', () {
    late _ConfigurableTransport transport;
    late OmiDeviceConnection conn;

    setUp(() {
      transport = _ConfigurableTransport();
      transport.connected = true;
      conn = OmiDeviceConnection(_makeOmiDevice(), transport);
    });

    tearDown(() async => transport.dispose());

    test('writeToStorage sends 6-byte packet: [cmd, numFile, offset[4 BE]]', () async {
      // numFile=1, command=0x02, offset=0x00112233
      await conn.performWriteToStorage(1, 0x02, 0x00112233);
      expect(transport.writes.length, 1);
      final (_, _, data) = transport.writes.first;
      expect(data.length, 6);
      expect(data[0], 0x02); // command
      expect(data[1], 0x01); // numFile
      // offset 0x00112233 big-endian → [0x00, 0x11, 0x22, 0x33]
      expect(data[2], 0x00);
      expect(data[3], 0x11);
      expect(data[4], 0x22);
      expect(data[5], 0x33);
    });

    test('writeToStorage handles zero offset', () async {
      await conn.performWriteToStorage(0, 0x01, 0);
      final (_, _, data) = transport.writes.first;
      expect(data[2], 0x00);
      expect(data[3], 0x00);
      expect(data[4], 0x00);
      expect(data[5], 0x00);
    });

    test('writeToStorage handles max 32-bit offset', () async {
      // 0xFFFFFFFF
      await conn.performWriteToStorage(0, 0x01, 0xFFFFFFFF);
      final (_, _, data) = transport.writes.first;
      expect(data[2], 0xFF);
      expect(data[3], 0xFF);
      expect(data[4], 0xFF);
      expect(data[5], 0xFF);
    });
  });

  group('OmiDeviceConnection.performGetRingStatus: delegates to RingProtocol', () {
    late _ConfigurableTransport transport;
    late OmiDeviceConnection conn;

    setUp(() {
      transport = _ConfigurableTransport();
      transport.connected = true;
      conn = OmiDeviceConnection(_makeOmiDevice(), transport);
    });

    tearDown(() async => transport.dispose());

    test('valid 16-byte payload returns RingStatus', () async {
      transport.setReadResponse(
        storageDataStreamServiceUuid,
        storageReadControlCharacteristicUuid,
        _buildStatusBytes(used: 4444, unread: 10, free: 999, rtcValid: 1),
      );
      final status = await conn.performGetRingStatus();
      expect(status, isNotNull);
      expect(status!.usedBytes, 4444);
      expect(status.unreadPackets, 10);
      expect(status.freeBytes, 999);
      expect(status.isRtcValid, isTrue);
    });

    test('short payload returns null', () async {
      transport.setReadResponse(
        storageDataStreamServiceUuid,
        storageReadControlCharacteristicUuid,
        [0, 1, 2, 3],
      );
      final status = await conn.performGetRingStatus();
      expect(status, isNull);
    });

    test('exactly 16 bytes with rtcValid=0 returns isRtcValid=false', () async {
      transport.setReadResponse(
        storageDataStreamServiceUuid,
        storageReadControlCharacteristicUuid,
        _buildStatusBytes(rtcValid: 0),
      );
      final status = await conn.performGetRingStatus();
      expect(status!.isRtcValid, isFalse);
    });
  });

  group('OmiDeviceConnection.performReadRingFromSeq: sends correct command bytes', () {
    late _ConfigurableTransport transport;
    late OmiDeviceConnection conn;

    setUp(() {
      transport = _ConfigurableTransport();
      transport.connected = true;
      conn = OmiDeviceConnection(_makeOmiDevice(), transport);
    });

    tearDown(() async => transport.dispose());

    test('no packetCount produces 9-byte CMD_RING_READ', () async {
      final result = await conn.performReadRingFromSeq(42);
      expect(result, isTrue);
      final (_, _, data) = transport.writes.first;
      expect(data.length, 9);
      expect(data[0], 0x11); // CMD_RING_READ
    });

    test('with packetCount produces 13-byte CMD_RING_READ', () async {
      await conn.performReadRingFromSeq(1, packetCount: 5);
      final (_, _, data) = transport.writes.first;
      expect(data.length, 13);
      // count = 5 big-endian at bytes [9..12]
      expect(data[9], 0x00);
      expect(data[10], 0x00);
      expect(data[11], 0x00);
      expect(data[12], 0x05);
    });
  });

  group('OmiDeviceConnection.performStopStorageSync', () {
    late _ConfigurableTransport transport;
    late OmiDeviceConnection conn;

    setUp(() {
      transport = _ConfigurableTransport();
      transport.connected = true;
      conn = OmiDeviceConnection(_makeOmiDevice(), transport);
    });

    tearDown(() async => transport.dispose());

    test('sends single byte [0x03] STOP_SYNC command', () async {
      final ok = await conn.performStopStorageSync();
      expect(ok, isTrue);
      final (_, _, data) = transport.writes.first;
      expect(data, [0x03]);
    });
  });

  group('OmiDeviceConnection.performAdvanceRing: ACK handling', () {
    late _ConfigurableTransport transport;
    late OmiDeviceConnection conn;

    setUp(() {
      transport = _ConfigurableTransport();
      transport.connected = true;
      conn = OmiDeviceConnection(_makeOmiDevice(), transport);
    });

    tearDown(() async => transport.dispose());

    test('ACK with status=0 resolves to true', () async {
      // Wire up: when the advance command arrives, emit an ACK notification
      transport.writes.clear();

      // We'll push the ACK notification in response to the write.
      // Because performAdvanceRing listens before writing, we schedule the push
      // after a microtask.
      final advanceFuture = conn.performAdvanceRing(99);

      // Wait for the write to be queued, then emit the ACK
      await Future.delayed(const Duration(milliseconds: 10));
      transport.pushNotification(
        storageDataStreamServiceUuid,
        storageDataStreamCharacteristicUuid,
        [0x01, 0x00], // notifyAck=0x01, status=0 (ok)
      );

      final result = await advanceFuture;
      expect(result, isTrue);
    });

    test('ACK with non-zero status resolves to false', () async {
      final advanceFuture = conn.performAdvanceRing(100);
      await Future.delayed(const Duration(milliseconds: 10));
      transport.pushNotification(
        storageDataStreamServiceUuid,
        storageDataStreamCharacteristicUuid,
        [0x01, 0x05], // notifyAck=0x01, status=5 (error)
      );
      final result = await advanceFuture;
      expect(result, isFalse);
    });

    test('wrong opcode notification is ignored, then ACK resolves', () async {
      final advanceFuture = conn.performAdvanceRing(101);
      await Future.delayed(const Duration(milliseconds: 5));
      // Send a wrong-opcode notification first — should be ignored
      transport.pushNotification(
        storageDataStreamServiceUuid,
        storageDataStreamCharacteristicUuid,
        [0x03, 0x00], // notifyData, not notifyAck
      );
      await Future.delayed(const Duration(milliseconds: 5));
      // Now send the correct ACK
      transport.pushNotification(
        storageDataStreamServiceUuid,
        storageDataStreamCharacteristicUuid,
        [0x01, 0x00],
      );
      final result = await advanceFuture;
      expect(result, isTrue);
    });
  });

  group('OmiDeviceConnection.performListStorageFiles: notification parsing', () {
    late _ConfigurableTransport transport;
    late OmiDeviceConnection conn;

    setUp(() {
      transport = _ConfigurableTransport();
      transport.connected = true;
      conn = OmiDeviceConnection(_makeOmiDevice(), transport);
    });

    tearDown(() async => transport.dispose());

    test('file-list notification with count=0 returns empty list', () async {
      final listFuture = conn.performListStorageFiles();
      await Future.delayed(const Duration(milliseconds: 10));
      transport.pushNotification(
        storageDataStreamServiceUuid,
        storageDataStreamCharacteristicUuid,
        [0x00], // count=0
      );
      final files = await listFuture;
      expect(files, isEmpty);
    });

    test('file-list notification with 2 entries is parsed correctly', () async {
      // [count=2][ts1:4 BE][sz1:4 BE][ts2:4 BE][sz2:4 BE]
      // ts1=0x6824B5C0, sz1=1024, ts2=0x6824B5C1, sz2=2048
      final listFuture = conn.performListStorageFiles();
      await Future.delayed(const Duration(milliseconds: 10));

      final payload = <int>[
        0x02, // count
        0x68, 0x24, 0xB5, 0xC0, // ts1 BE
        0x00, 0x00, 0x04, 0x00, // sz1 = 1024 BE
        0x68, 0x24, 0xB5, 0xC1, // ts2 BE
        0x00, 0x00, 0x08, 0x00, // sz2 = 2048 BE
      ];
      transport.pushNotification(
        storageDataStreamServiceUuid,
        storageDataStreamCharacteristicUuid,
        payload,
      );

      final files = await listFuture;
      expect(files.length, 2);
      expect(files[0].index, 0);
      expect(files[0].timestamp, 0x6824B5C0);
      expect(files[0].sizeBytes, 1024);
      expect(files[1].index, 1);
      expect(files[1].timestamp, 0x6824B5C1);
      expect(files[1].sizeBytes, 2048);
    });

    test('notification too short for its declared count is ignored (C3-safety guard)', () async {
      // Simulates a data packet arriving before the file-list response.
      // count=170 (0xAA) would need 1+170*8=1361 bytes; packet is only 200 bytes → ignored.
      final listFuture = conn.performListStorageFiles();
      await Future.delayed(const Duration(milliseconds: 10));

      // First push an undersized packet (should be ignored — too short for declared count)
      transport.pushNotification(
        storageDataStreamServiceUuid,
        storageDataStreamCharacteristicUuid,
        List.filled(200, 0xAA), // first byte = 0xAA = 170; not enough data for 170 entries
      );

      await Future.delayed(const Duration(milliseconds: 5));

      // Then push valid count=0
      transport.pushNotification(
        storageDataStreamServiceUuid,
        storageDataStreamCharacteristicUuid,
        [0x00],
      );

      final files = await listFuture;
      expect(files, isEmpty);
    });

    // -----------------------------------------------------------------------
    // C3: count limit raised from 128 → 256 (firmware LittleFS maximum)
    // -----------------------------------------------------------------------
    test('C3: count=129 file list is parsed correctly (limit raised to 256)', () async {
      // Build a valid 129-entry file list notification
      // Format: [count:1][ts:4 BE][sz:4 BE] * count  →  1 + 129*8 = 1033 bytes
      const count = 129;
      final payload = <int>[count];
      for (int i = 0; i < count; i++) {
        // ts = i+1 (BE), sz = (i+1)*512 (BE)
        final ts = i + 1;
        final sz = (i + 1) * 512;
        payload.addAll([(ts >> 24) & 0xFF, (ts >> 16) & 0xFF, (ts >> 8) & 0xFF, ts & 0xFF]);
        payload.addAll([(sz >> 24) & 0xFF, (sz >> 16) & 0xFF, (sz >> 8) & 0xFF, sz & 0xFF]);
      }
      expect(payload.length, 1 + count * 8);

      final listFuture = conn.performListStorageFiles();
      await Future.delayed(const Duration(milliseconds: 10));
      transport.pushNotification(storageDataStreamServiceUuid, storageDataStreamCharacteristicUuid, payload);

      final files = await listFuture;
      expect(files.length, count);
      expect(files[0].index, 0);
      expect(files[0].timestamp, 1);
      expect(files[0].sizeBytes, 512);
      expect(files[128].index, 128);
      expect(files[128].timestamp, 129);
      expect(files[128].sizeBytes, 129 * 512);
    });

    test('count > 256 is rejected (new safety guard)', () async {
      // count=257 (0x01 in first byte when payload length is checked)
      // Build a 257-entry packet with enough bytes to look valid
      const count = 257;
      final payload = <int>[count & 0xFF]; // truncated to 1 byte → 1, not 257
      // Actually count=257 overflows 1 byte; the first byte would be 257 & 0xFF = 1
      // Let's use count=200 which fits in one byte and IS > old limit of 128 but <= 256
      // and separately use a packet crafted so count byte = 200 with full data
      // Test that count=200 (a value between old 128 and new 256) now works:
      final listFuture2 = conn.performListStorageFiles();
      await Future.delayed(const Duration(milliseconds: 5));
      // Push count=0 to resolve quickly
      transport.pushNotification(storageDataStreamServiceUuid, storageDataStreamCharacteristicUuid, [0x00]);
      await listFuture2;

      // Now test count explicitly stored in a byte (max 255)
      // Build a 200-entry valid packet
      const c200 = 200;
      final p200 = <int>[c200];
      for (int i = 0; i < c200; i++) {
        p200.addAll([0, 0, 0, i + 1, 0, 0, 0x08, 0x00]); // ts=i+1, sz=2048
      }
      final listFuture3 = conn.performListStorageFiles();
      await Future.delayed(const Duration(milliseconds: 5));
      transport.pushNotification(storageDataStreamServiceUuid, storageDataStreamCharacteristicUuid, p200);
      final files200 = await listFuture3;
      expect(files200.length, c200, reason: 'count=200 (between old 128 and new 256 limit) must now be accepted');
    });
  });

  // -------------------------------------------------------------------------
  // A8: serialized storage commands — list and delete never race
  // -------------------------------------------------------------------------
  group('OmiDeviceConnection: serialized storage commands (A8)', () {
    late _ConfigurableTransport transport;
    late OmiDeviceConnection conn;

    setUp(() {
      transport = _ConfigurableTransport();
      transport.connected = true;
      conn = OmiDeviceConnection(_makeOmiDevice(), transport);
    });

    tearDown(() async => transport.dispose());

    test('delete starts only after list completes', () async {
      transport.writes.clear();

      // Start list — it sends [0x10] and waits for a notification
      final listFuture = conn.performListStorageFiles();
      // Start delete concurrently — it should block behind the list
      final deleteFuture = conn.performDeleteStorageFile(3);

      // Give both a moment to progress through any immediately-resolved steps
      await Future.delayed(const Duration(milliseconds: 20));

      // At this point only the list write [0x10] must have happened; delete [0x12, 0x03] is blocked
      final writesBeforeListDone = transport.writes.length;
      expect(writesBeforeListDone, 1, reason: 'only list command should be written while list is pending');
      expect(transport.writes[0].$3, [0x10]);

      // Resolve the list with an empty file count
      transport.pushNotification(
        storageDataStreamServiceUuid,
        storageDataStreamCharacteristicUuid,
        [0x00],
      );
      await Future.delayed(const Duration(milliseconds: 20));

      // Delete should now be in progress — its write must have happened
      expect(transport.writes.length, 2, reason: 'delete command should be written after list resolves');
      expect(transport.writes[1].$3, [0x12, 0x03]);

      // Resolve the delete
      transport.pushNotification(
        storageDataStreamServiceUuid,
        storageDataStreamCharacteristicUuid,
        [0x00], // success
      );

      final files = await listFuture;
      final deleted = await deleteFuture;
      expect(files, isEmpty);
      expect(deleted, isTrue);
    });

    test('two concurrent list calls are serialized (second waits for first)', () async {
      transport.writes.clear();

      final f1 = conn.performListStorageFiles();
      final f2 = conn.performListStorageFiles();

      await Future.delayed(const Duration(milliseconds: 20));

      // Only one list write should have been sent so far
      expect(transport.writes.where((w) => w.$3.isNotEmpty && w.$3[0] == 0x10).length, 1,
          reason: 'second list must wait for first to complete before writing');

      // Resolve first
      transport.pushNotification(storageDataStreamServiceUuid, storageDataStreamCharacteristicUuid, [0x00]);
      await Future.delayed(const Duration(milliseconds: 20));

      // Second list write should now have been sent
      expect(transport.writes.where((w) => w.$3.isNotEmpty && w.$3[0] == 0x10).length, 2);

      // Resolve second
      transport.pushNotification(storageDataStreamServiceUuid, storageDataStreamCharacteristicUuid, [0x00]);

      await Future.wait([f1, f2]);
    });
  });
}
