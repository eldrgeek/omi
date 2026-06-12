import 'package:flutter_test/flutter_test.dart';

import 'package:omi/backend/schema/bt_device/bt_device.dart';

void main() {
  // ---------------------------------------------------------------------------
  // BleAudioCodec — codec ID → enum mapping (mirrors DeviceConnection.performGetAudioCodec)
  // ---------------------------------------------------------------------------
  group('BleAudioCodec.isOpusSupported', () {
    test('opus and opusFS320 are supported', () {
      expect(BleAudioCodec.opus.isOpusSupported(), isTrue);
      expect(BleAudioCodec.opusFS320.isOpusSupported(), isTrue);
    });

    test('pcm8, pcm16, aac, lc3FS1030, mulaw variants are not opus-supported', () {
      for (final codec in [
        BleAudioCodec.pcm8,
        BleAudioCodec.pcm16,
        BleAudioCodec.mulaw8,
        BleAudioCodec.mulaw16,
        BleAudioCodec.aac,
        BleAudioCodec.lc3FS1030,
        BleAudioCodec.unknown,
      ]) {
        expect(codec.isOpusSupported(), isFalse, reason: 'Expected $codec to NOT be opus-supported');
      }
    });
  });

  group('BleAudioCodec.getFramesPerSecond', () {
    test('opusFS320 is 50fps; others are 100fps', () {
      expect(BleAudioCodec.opusFS320.getFramesPerSecond(), 50);
      expect(BleAudioCodec.opus.getFramesPerSecond(), 100);
      expect(BleAudioCodec.pcm8.getFramesPerSecond(), 100);
    });
  });

  group('BleAudioCodec.getFramesLengthInBytes', () {
    test('opusFS320 frame is 160 bytes; others are 80 bytes', () {
      expect(BleAudioCodec.opusFS320.getFramesLengthInBytes(), 160);
      expect(BleAudioCodec.opus.getFramesLengthInBytes(), 80);
      expect(BleAudioCodec.pcm8.getFramesLengthInBytes(), 80);
    });
  });

  group('BleAudioCodec.getFrameSize (PDM)', () {
    test('opusFS320 PDM frame is 320; others are 160', () {
      expect(BleAudioCodec.opusFS320.getFrameSize(), 320);
      expect(BleAudioCodec.opus.getFrameSize(), 160);
    });
  });

  group('BleAudioCodec.isCustomSttSupported', () {
    test('pcm8, pcm16, opus, opusFS320 support custom STT', () {
      for (final codec in [
        BleAudioCodec.pcm8,
        BleAudioCodec.pcm16,
        BleAudioCodec.opus,
        BleAudioCodec.opusFS320,
      ]) {
        expect(codec.isCustomSttSupported, isTrue, reason: '$codec should support custom STT');
      }
    });

    test('mulaw, aac, lc3FS1030, unknown do not support custom STT', () {
      for (final codec in [
        BleAudioCodec.mulaw8,
        BleAudioCodec.mulaw16,
        BleAudioCodec.aac,
        BleAudioCodec.lc3FS1030,
        BleAudioCodec.unknown,
      ]) {
        expect(codec.isCustomSttSupported, isFalse, reason: '$codec should NOT support custom STT');
      }
    });
  });

  // ---------------------------------------------------------------------------
  // mapCodecToName / mapNameToCodec — round-trip
  // ---------------------------------------------------------------------------
  group('mapCodecToName / mapNameToCodec round-trip', () {
    const knownCodecs = [
      BleAudioCodec.pcm8,
      BleAudioCodec.pcm16,
      BleAudioCodec.opus,
      BleAudioCodec.opusFS320,
      BleAudioCodec.aac,
      BleAudioCodec.lc3FS1030,
    ];

    for (final codec in knownCodecs) {
      test('$codec round-trips via name', () {
        final name = mapCodecToName(codec);
        expect(mapNameToCodec(name), codec);
      });
    }

    test('unknown name falls back to pcm8', () {
      expect(mapNameToCodec('totally_unknown_codec'), BleAudioCodec.pcm8);
    });
  });

  // ---------------------------------------------------------------------------
  // mapCodecToBitDepth — specific known values
  // ---------------------------------------------------------------------------
  group('mapCodecToBitDepth', () {
    test('pcm8 is 8-bit', () {
      expect(mapCodecToBitDepth(BleAudioCodec.pcm8), 8);
    });

    test('pcm16, opus, opusFS320, lc3FS1030 are 16-bit', () {
      for (final codec in [
        BleAudioCodec.pcm16,
        BleAudioCodec.opus,
        BleAudioCodec.opusFS320,
        BleAudioCodec.lc3FS1030,
      ]) {
        expect(mapCodecToBitDepth(codec), 16, reason: '$codec should be 16-bit');
      }
    });
  });

  // ---------------------------------------------------------------------------
  // BleAudioCodec.toFormattedString — human-readable labels
  // ---------------------------------------------------------------------------
  group('BleAudioCodec.toFormattedString', () {
    test('opusFS320 shows "(320)" suffix', () {
      expect(BleAudioCodec.opusFS320.toFormattedString(), contains('320'));
    });

    test('opus label contains "OPUS"', () {
      expect(BleAudioCodec.opus.toFormattedString().toUpperCase(), contains('OPUS'));
    });

    test('pcm8 label contains "8"', () {
      expect(BleAudioCodec.pcm8.toFormattedString(), contains('8'));
    });
  });
}
