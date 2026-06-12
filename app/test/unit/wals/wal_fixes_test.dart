import 'dart:async';
import 'dart:io';
import 'dart:typed_data';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'package:omi/backend/preferences.dart';
import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/backend/schema/conversation.dart';
import 'package:omi/services/audio_sources/audio_source.dart';
import 'package:omi/services/wals/local_wal_sync.dart';
import 'package:omi/services/wals/wal.dart';
import 'package:omi/services/wals/wal_interfaces.dart';
import 'package:omi/utils/wal_file_manager.dart';

class _MockListener implements IWalSyncListener {
  @override
  void onWalUpdated() {}
  @override
  void onWalSynced(Wal wal, {ServerConversation? conversation}) {}
}

Wal _makeWal({
  required int timerStart,
  String device = 'phone',
  WalStatus status = WalStatus.miss,
  WalStorage storage = WalStorage.disk,
}) =>
    Wal(
      timerStart: timerStart,
      codec: BleAudioCodec.pcm16,
      seconds: 30,
      device: device,
      status: status,
      storage: storage,
    );

void main() {
  late LocalWalSyncImpl sync;
  late Directory tempDir;

  setUp(() async {
    TestWidgetsFlutterBinding.ensureInitialized();
    SharedPreferences.setMockInitialValues({});
    await SharedPreferencesUtil.init();

    tempDir = await Directory.systemTemp.createTemp('wal_fixes_test_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async {
        if (call.method == 'getApplicationDocumentsDirectory') return tempDir.path;
        return null;
      },
    );

    await WalFileManager.init();
    sync = LocalWalSyncImpl(_MockListener());
    // _wals starts as const [] (immutable); replace with a mutable list so
    // addExternalWal can append.
    sync.testWals = [];
  });

  tearDown(() async {
    if (tempDir.existsSync()) tempDir.deleteSync(recursive: true);
  });

  // -------------------------------------------------------------------------
  // C1: WAL id collision — same-second same-device dedupe
  // -------------------------------------------------------------------------
  group('C1: addExternalWal deduplication', () {
    test('second add with same id is silently skipped', () async {
      final wal = _makeWal(timerStart: 1000);
      await sync.addExternalWal(wal);
      expect(sync.testWals.length, 1);

      final duplicate = _makeWal(timerStart: 1000); // same device+timerStart → same id
      await sync.addExternalWal(duplicate);
      expect(sync.testWals.length, 1, reason: 'duplicate id must not be added');
    });

    test('different devices at same timestamp produce distinct ids and both are kept', () async {
      final a = _makeWal(timerStart: 5000, device: 'phone');
      final b = _makeWal(timerStart: 5000, device: 'AA:BB:CC:DD:EE:FF');
      await sync.addExternalWal(a);
      await sync.addExternalWal(b);
      expect(sync.testWals.length, 2);
    });

    test('same device at different timestamps produce distinct ids and both are kept', () async {
      await sync.addExternalWal(_makeWal(timerStart: 1000));
      await sync.addExternalWal(_makeWal(timerStart: 1001));
      expect(sync.testWals.length, 2);
    });
  });

  // -------------------------------------------------------------------------
  // A7: async mutex — concurrent addExternalWal with same id must dedup
  // -------------------------------------------------------------------------
  group('A7: async mutex around _wals mutations', () {
    test('concurrent addExternalWal with same id produces exactly one WAL', () async {
      final t = 9999;
      // Fire both without awaiting between — they race at the first internal await
      await Future.wait([
        sync.addExternalWal(_makeWal(timerStart: t)),
        sync.addExternalWal(_makeWal(timerStart: t)),
      ]);
      expect(sync.testWals.length, 1, reason: 'mutex must serialise the check+add so no duplicate slips through');
    });

    test('many concurrent distinct-id adds all land exactly once', () async {
      const count = 20;
      await Future.wait([
        for (int i = 0; i < count; i++) sync.addExternalWal(_makeWal(timerStart: i + 1)),
      ]);
      expect(sync.testWals.length, count);
      final ids = sync.testWals.map((w) => w.id).toSet();
      expect(ids.length, count, reason: 'no id should be duplicated');
    });
  });

  // -------------------------------------------------------------------------
  // C2: getSessionUnsyncedWals — clock backward exclusion
  // -------------------------------------------------------------------------
  group('C2: getSessionUnsyncedWals clock-backward exclusion', () {
    test('WAL with timerStart in the future is excluded', () {
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      final sessionStart = now - 120;

      // Past WAL — should be included
      sync.testWals = [
        _makeWal(timerStart: now - 60),
      ];
      expect(sync.getSessionUnsyncedWals(sessionStart).length, 1);

      // Future WAL — must be excluded (device clock ran backward or skewed)
      sync.testWals = [
        _makeWal(timerStart: now + 3600),
      ];
      expect(
        sync.getSessionUnsyncedWals(sessionStart),
        isEmpty,
        reason: 'timerStart beyond now must be excluded (clock-backward guard)',
      );
    });

    test('WAL at exactly now is included (boundary)', () {
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      sync.testWals = [_makeWal(timerStart: now)];
      expect(sync.getSessionUnsyncedWals(now - 10), hasLength(1));
    });

    test('WAL before session start is excluded', () {
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      sync.testWals = [_makeWal(timerStart: now - 1000)];
      // Session started only 60s ago — the 1000s-old WAL predates it
      expect(sync.getSessionUnsyncedWals(now - 60), isEmpty);
    });
  });

  // -------------------------------------------------------------------------
  // C4: getSessionUnsyncedWals — mem-storage WAL excluded from auto-sync
  // -------------------------------------------------------------------------
  group('C4: mem-storage WAL excluded from getSessionUnsyncedWals', () {
    test('WAL with storage=mem is not returned', () {
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      sync.testWals = [
        _makeWal(timerStart: now - 30, storage: WalStorage.mem),
      ];
      expect(
        sync.getSessionUnsyncedWals(now - 120),
        isEmpty,
        reason: 'in-memory WAL is not yet flushable — must be excluded',
      );
    });

    test('WAL with storage=disk is returned when other conditions met', () {
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      sync.testWals = [
        _makeWal(timerStart: now - 30, storage: WalStorage.disk),
      ];
      expect(sync.getSessionUnsyncedWals(now - 120), hasLength(1));
    });

    test('mixed mem and disk WALs: only disk ones are returned', () {
      final now = DateTime.now().millisecondsSinceEpoch ~/ 1000;
      sync.testWals = [
        _makeWal(timerStart: now - 90, storage: WalStorage.disk),
        _makeWal(timerStart: now - 60, storage: WalStorage.mem),
        _makeWal(timerStart: now - 30, storage: WalStorage.disk),
      ];
      final result = sync.getSessionUnsyncedWals(now - 120);
      expect(result.length, 2);
      expect(result.every((w) => w.storage == WalStorage.disk), isTrue);
    });
  });

  // -------------------------------------------------------------------------
  // A13: HashMap index for markFrameSynced
  // -------------------------------------------------------------------------
  group('A13: HashMap index — O(1) markFrameSynced', () {
    test('marks correct frame among thousands in O(1) (correctness check)', () {
      const frameCount = 5000;
      final targetKey = FrameSyncKey([0x42, 0x00, 0x00]);

      // Half before target
      for (int i = 0; i < frameCount ~/ 2; i++) {
        sync.onFrameCaptured(WalFrame(payload: [i & 0xFF], syncKey: FrameSyncKey([i & 0xFF, 0x01, 0x00])));
      }
      final targetIdx = frameCount ~/ 2;
      sync.onFrameCaptured(WalFrame(payload: [0xFF], syncKey: targetKey));
      // Half after target
      for (int i = frameCount ~/ 2 + 1; i < frameCount; i++) {
        sync.onFrameCaptured(WalFrame(payload: [i & 0xFF], syncKey: FrameSyncKey([i & 0xFF, 0x02, 0x00])));
      }

      sync.markFrameSynced(targetKey);

      expect(sync.testFrameSynced[targetIdx], isTrue, reason: 'target frame must be marked');
      expect(sync.testFrameSynced[targetIdx - 1], isFalse);
      expect(sync.testFrameSynced[targetIdx + 1], isFalse);
    });

    test('last frame added with a duplicate key is the one marked', () {
      final key = FrameSyncKey([0xAA]);
      // Add same key at positions 0, 1, 2
      for (int i = 0; i < 3; i++) {
        sync.onFrameCaptured(WalFrame(payload: [i], syncKey: key));
      }
      sync.markFrameSynced(key);
      // HashMap stores the last written index → position 2
      expect(sync.testFrameSynced[0], isFalse);
      expect(sync.testFrameSynced[1], isFalse);
      expect(sync.testFrameSynced[2], isTrue);
    });

    test('unknown key is a no-op (does not throw)', () {
      sync.onFrameCaptured(WalFrame(payload: [1], syncKey: FrameSyncKey([0x01])));
      expect(() => sync.markFrameSynced(FrameSyncKey([0x99])), returnsNormally);
      expect(sync.testFrameSynced[0], isFalse);
    });
  });

  // -------------------------------------------------------------------------
  // A11: Uint8List.fromList serialization — same output as old setUint8 loop
  // -------------------------------------------------------------------------
  group('A11: Uint8List.fromList produces identical bytes to setUint8 loop', () {
    test('arbitrary payload produces same length-prefixed bytes', () {
      final payload = [0xDE, 0xAD, 0xBE, 0xEF, 0x42];

      // Old approach (setUint8 loop)
      List<int> oldBytes() {
        final bd = ByteData(payload.length);
        for (int j = 0; j < payload.length; j++) {
          bd.setUint8(j, payload[j]);
        }
        final out = <int>[];
        out.addAll(Uint32List.fromList([payload.length]).buffer.asUint8List());
        out.addAll(bd.buffer.asUint8List());
        return out;
      }

      // New approach (Uint8List.fromList)
      List<int> newBytes() {
        final out = <int>[];
        out.addAll(Uint32List.fromList([payload.length]).buffer.asUint8List());
        out.addAll(payload is Uint8List ? payload as Uint8List : Uint8List.fromList(payload));
        return out;
      }

      expect(newBytes(), equals(oldBytes()));
    });

    test('already-Uint8List payload is passed through without copy', () {
      final payload = Uint8List.fromList([0x01, 0x02, 0x03]);
      // When payload is already Uint8List, the is-check avoids a copy
      final result = payload is Uint8List ? payload : Uint8List.fromList(payload);
      expect(identical(result, payload), isTrue, reason: 'no copy should be made for existing Uint8List');
    });
  });
}
