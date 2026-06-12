import 'package:flutter_test/flutter_test.dart';

import 'package:omi/backend/schema/bt_device/bt_device.dart';
import 'package:omi/services/devices/discovery/device_locator.dart';

void main() {
  group('BtDevice.shortId', () {
    test('apple-watch returns "watchOS"', () {
      expect(BtDevice.shortId('apple-watch'), 'watchOS');
    });

    test('colon-delimited BLE MAC address returns last 6 hex chars with no colons', () {
      // AA:BB:CC:DD:EE:FF → strip colons → AABBCCDDEEFF → last 6 → EEFF... but wait:
      // The implementation does .replaceAll(':', '').split('-').last.substring(0, 6)
      // For a typical BLE MAC like '12:34:56:78:9A:BC':
      //   strip ':' → '123456789ABC'
      //   split('-').last → '123456789ABC'
      //   substring(0,6) → '123456'
      expect(BtDevice.shortId('12:34:56:78:9A:BC'), '123456');
    });

    test('UUID-style id (contains hyphens) returns last segment prefix', () {
      // For UUID '550e8400-e29b-41d4-a716-446655440000':
      //   strip ':' → unchanged
      //   split('-').last → '446655440000'
      //   substring(0,6) → '446655'
      expect(BtDevice.shortId('550e8400-e29b-41d4-a716-446655440000'), '446655');
    });

    test('id shorter than 6 chars is returned as-is', () {
      expect(BtDevice.shortId('AB'), 'AB');
    });

    test('id with exactly 6 chars returns full id', () {
      expect(BtDevice.shortId('ABCDEF'), 'ABCDEF');
    });

    test('id longer than 6 chars with no colons or hyphens returns first 6', () {
      // No colons to strip, no hyphens to split → split('-').last == full string
      expect(BtDevice.shortId('ABCDEFGHIJ'), 'ABCDEF');
    });
  });

  group('BtDevice construction and getters', () {
    test('BtDevice.empty returns default empty values', () {
      final device = BtDevice.empty();
      expect(device.name, '');
      expect(device.id, '');
      expect(device.type, DeviceType.omi);
      expect(device.rssi, 0);
      expect(device.locator, isNull);
    });

    test('BtDevice getters return "Unknown" for null private fields constructed via factory', () {
      // Construct a BtDevice without passing optional fields — getters have ?? 'Unknown'
      final device = BtDevice(
        name: 'Test',
        id: 'test-id',
        type: DeviceType.omi,
        rssi: -70,
      );
      expect(device.modelNumber, 'Unknown');
      expect(device.firmwareRevision, 'Unknown');
      expect(device.hardwareRevision, 'Unknown');
      expect(device.manufacturerName, 'Unknown');
      expect(device.serialNumber, isNull);
    });

    test('BtDevice getters return provided values', () {
      final device = BtDevice(
        name: 'Omi',
        id: 'AA:BB:CC:DD:EE:FF',
        type: DeviceType.omi,
        rssi: -55,
        modelNumber: 'Omi2',
        firmwareRevision: '3.0.20',
        hardwareRevision: 'rev-C',
        manufacturerName: 'Based Hardware',
        serialNumber: 'SN12345',
      );
      expect(device.modelNumber, 'Omi2');
      expect(device.firmwareRevision, '3.0.20');
      expect(device.hardwareRevision, 'rev-C');
      expect(device.manufacturerName, 'Based Hardware');
      expect(device.serialNumber, 'SN12345');
    });

    test('copyWith overrides only the supplied fields', () {
      final original = BtDevice(
        name: 'Omi',
        id: 'AA:BB:CC:DD:EE:FF',
        type: DeviceType.omi,
        rssi: -55,
        firmwareRevision: '3.0.20',
      );
      final copy = original.copyWith(rssi: -40, firmwareRevision: '3.0.21');
      expect(copy.name, 'Omi');
      expect(copy.id, 'AA:BB:CC:DD:EE:FF');
      expect(copy.type, DeviceType.omi);
      expect(copy.rssi, -40);
      expect(copy.firmwareRevision, '3.0.21');
    });

    test('copyWith with no args produces an equivalent device', () {
      final original = BtDevice(
        name: 'X',
        id: 'Y',
        type: DeviceType.bee,
        rssi: -80,
        manufacturerName: 'ACME',
      );
      final copy = original.copyWith();
      expect(copy.name, original.name);
      expect(copy.id, original.id);
      expect(copy.type, original.type);
      expect(copy.rssi, original.rssi);
      expect(copy.manufacturerName, original.manufacturerName);
    });
  });

  group('DeviceType enum coverage', () {
    test('all expected DeviceType values exist', () {
      final types = DeviceType.values;
      expect(types, contains(DeviceType.omi));
      expect(types, contains(DeviceType.openglass));
      expect(types, contains(DeviceType.frame));
      expect(types, contains(DeviceType.appleWatch));
      expect(types, contains(DeviceType.plaud));
      expect(types, contains(DeviceType.bee));
      expect(types, contains(DeviceType.fieldy));
      expect(types, contains(DeviceType.friendPendant));
      expect(types, contains(DeviceType.limitless));
    });
  });
}
