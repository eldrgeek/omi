import 'package:flutter_test/flutter_test.dart';

import 'package:omi/services/devices/discovery/device_locator.dart';

void main() {
  group('DeviceLocator.bluetooth', () {
    test('stores kind=bluetooth and bluetoothId', () {
      final loc = DeviceLocator.bluetooth(deviceId: 'AA:BB:CC:DD:EE:FF');
      expect(loc.kind, TransportKind.bluetooth);
      expect(loc.bluetoothId, 'AA:BB:CC:DD:EE:FF');
      expect(loc.extras, isEmpty);
    });

    test('accepts extras map', () {
      final loc = DeviceLocator.bluetooth(
        deviceId: 'AA:BB:CC:DD:EE:FF',
        extras: {'rssi': -60},
      );
      expect(loc.extras['rssi'], -60);
    });
  });

  group('DeviceLocator.watchConnectivity', () {
    test('stores kind=watchConnectivity, bluetoothId is null', () {
      final loc = DeviceLocator.watchConnectivity();
      expect(loc.kind, TransportKind.watchConnectivity);
      expect(loc.bluetoothId, isNull);
    });
  });

  group('DeviceLocator serialization round-trip', () {
    test('bluetooth locator round-trips through toJson/fromJson', () {
      final original = DeviceLocator.bluetooth(
        deviceId: 'DE:AD:BE:EF:00:01',
        extras: {'bond': true},
      );
      final json = original.toJson();
      final restored = DeviceLocator.fromJson(json);

      expect(restored.kind, original.kind);
      expect(restored.bluetoothId, original.bluetoothId);
      // extras survive round-trip
      expect(restored.extras['bond'], true);
    });

    test('watchConnectivity locator round-trips through toJson/fromJson', () {
      final original = DeviceLocator.watchConnectivity();
      final json = original.toJson();
      final restored = DeviceLocator.fromJson(json);

      expect(restored.kind, TransportKind.watchConnectivity);
      expect(restored.bluetoothId, isNull);
    });

    test('fromJson preserves empty extras when extras is null in json', () {
      // Simulate a stored JSON that has a null extras field
      final json = {
        'kind': TransportKind.bluetooth.index,
        'bluetoothId': 'AA:BB:CC:DD:EE:FF',
        'extras': null,
      };
      final loc = DeviceLocator.fromJson(json);
      expect(loc.extras, isEmpty);
    });

    test('toJson produces the correct kind index for bluetooth', () {
      final loc = DeviceLocator.bluetooth(deviceId: 'X');
      expect(loc.toJson()['kind'], TransportKind.bluetooth.index);
    });

    test('toJson produces the correct kind index for watchConnectivity', () {
      final loc = DeviceLocator.watchConnectivity();
      expect(loc.toJson()['kind'], TransportKind.watchConnectivity.index);
    });
  });
}
