import 'package:flutter_test/flutter_test.dart';

import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/services/devices/device_connection.dart';
import 'package:omi/services/devices/discovery/device_locator.dart';
import 'package:omi/services/devices/omi_connection.dart';
import 'package:omi/services/devices/omiglass_connection.dart';
import 'package:omi/services/devices/bee_connection.dart';
import 'package:omi/services/devices/plaud_connection.dart';
import 'package:omi/services/devices/friend_pendant_connection.dart';
import 'package:omi/services/devices/limitless_connection.dart';
import 'package:omi/services/devices/apple_watch_connection.dart';
import 'package:omi/services/devices/fieldy_connection.dart';

// ---------------------------------------------------------------------------
// Helpers
// ---------------------------------------------------------------------------
BtDevice _device(DeviceType type, {String name = 'TestDevice', bool withBleLocator = true}) {
  return BtDevice(
    name: name,
    id: 'AA:BB:CC:DD:EE:FF',
    type: type,
    rssi: -60,
    locator: withBleLocator ? DeviceLocator.bluetooth(deviceId: 'AA:BB:CC:DD:EE:FF') : null,
  );
}

BtDevice _watchDevice() {
  return BtDevice(
    name: 'Apple Watch',
    id: 'apple-watch',
    type: DeviceType.appleWatch,
    rssi: -50,
    locator: DeviceLocator.watchConnectivity(),
  );
}

// ---------------------------------------------------------------------------
// Tests
// ---------------------------------------------------------------------------
void main() {
  // WatchTransport registers a Pigeon channel in its constructor, which requires
  // the Flutter services binding to be initialized.
  setUpAll(() {
    TestWidgetsFlutterBinding.ensureInitialized();
  });

  group('DeviceConnectionFactory.create: returns null without a locator', () {
    test('device without a locator returns null', () {
      final device = _device(DeviceType.omi, withBleLocator: false);
      expect(DeviceConnectionFactory.create(device), isNull);
    });
  });

  group('DeviceConnectionFactory.create: type dispatch', () {
    test('DeviceType.omi with non-glass name → OmiDeviceConnection', () {
      final conn = DeviceConnectionFactory.create(_device(DeviceType.omi, name: 'Omi Device'));
      expect(conn, isA<OmiDeviceConnection>());
    });

    test('DeviceType.openglass → OmiGlassConnection', () {
      final conn = DeviceConnectionFactory.create(_device(DeviceType.openglass));
      expect(conn, isA<OmiGlassConnection>());
    });

    test('DeviceType.omi with "glass" in name → OmiGlassConnection (name-based fallback)', () {
      final conn = DeviceConnectionFactory.create(
        _device(DeviceType.omi, name: 'OmiGlass Pro'),
      );
      expect(conn, isA<OmiGlassConnection>());
    });

    test('DeviceType.omi with "openglass" in name → OmiGlassConnection', () {
      final conn = DeviceConnectionFactory.create(
        _device(DeviceType.omi, name: 'OpenGlass v1'),
      );
      expect(conn, isA<OmiGlassConnection>());
    });

    test('DeviceType.omi with "omiglass" in name → OmiGlassConnection (case-insensitive)', () {
      final conn = DeviceConnectionFactory.create(
        _device(DeviceType.omi, name: 'OMIGLASS-Special'),
      );
      expect(conn, isA<OmiGlassConnection>());
    });

    test('DeviceType.bee → BeeDeviceConnection', () {
      final conn = DeviceConnectionFactory.create(_device(DeviceType.bee));
      expect(conn, isA<BeeDeviceConnection>());
    });

    test('DeviceType.plaud → PlaudDeviceConnection', () {
      final conn = DeviceConnectionFactory.create(_device(DeviceType.plaud));
      expect(conn, isA<PlaudDeviceConnection>());
    });

    test('DeviceType.friendPendant → FriendPendantDeviceConnection', () {
      final conn = DeviceConnectionFactory.create(_device(DeviceType.friendPendant));
      expect(conn, isA<FriendPendantDeviceConnection>());
    });

    test('DeviceType.limitless → LimitlessDeviceConnection', () {
      final conn = DeviceConnectionFactory.create(_device(DeviceType.limitless));
      expect(conn, isA<LimitlessDeviceConnection>());
    });

    test('DeviceType.appleWatch via watchConnectivity → AppleWatchDeviceConnection', () {
      final conn = DeviceConnectionFactory.create(_watchDevice());
      expect(conn, isA<AppleWatchDeviceConnection>());
    });

    test('DeviceType.fieldy → FieldyDeviceConnection', () {
      final conn = DeviceConnectionFactory.create(_device(DeviceType.fieldy));
      expect(conn, isA<FieldyDeviceConnection>());
    });
  });

  group('DeviceConnectionFactory.create: connection carries correct device reference', () {
    test('created connection has same device id as input', () {
      final device = _device(DeviceType.omi, name: 'Omi');
      final conn = DeviceConnectionFactory.create(device);
      expect(conn?.device.id, device.id);
    });

    test('created connection has correct device type', () {
      final device = _device(DeviceType.bee);
      final conn = DeviceConnectionFactory.create(device);
      expect(conn?.device.type, DeviceType.bee);
    });
  });
}
