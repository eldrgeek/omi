import 'package:flutter_test/flutter_test.dart';

import 'package:omi/backend/schema/bt_device/bt_device.dart';

void main() {
  group('ImageOrientation.fromValue', () {
    test('value 0 → orientation0', () {
      expect(ImageOrientation.fromValue(0), ImageOrientation.orientation0);
    });

    test('value 1 → orientation90', () {
      expect(ImageOrientation.fromValue(1), ImageOrientation.orientation90);
    });

    test('value 2 → orientation180', () {
      expect(ImageOrientation.fromValue(2), ImageOrientation.orientation180);
    });

    test('value 3 → orientation270', () {
      expect(ImageOrientation.fromValue(3), ImageOrientation.orientation270);
    });

    test('unknown value falls back to orientation0', () {
      expect(ImageOrientation.fromValue(99), ImageOrientation.orientation0);
      expect(ImageOrientation.fromValue(-1), ImageOrientation.orientation0);
      expect(ImageOrientation.fromValue(4), ImageOrientation.orientation0);
    });

    test('all valid firmware byte values (0-3) map to distinct orientations', () {
      final orientations = {
        ImageOrientation.fromValue(0),
        ImageOrientation.fromValue(1),
        ImageOrientation.fromValue(2),
        ImageOrientation.fromValue(3),
      };
      expect(orientations.length, 4);
    });
  });
}
