# Firmware Host Unit Tests

These tests run on the host (Linux/macOS) using a standard C compiler.
No Zephyr SDK, no nRF5340 hardware, no west toolchain required.

## What is tested

### test_battery.c — F5 fixes

Tests the battery voltage measurement and percentage calculation logic
extracted from `lib/core/lib/battery/battery.c`:

1. **Voltage divider precision** — verifies that the fixed multiply-before-divide
   formula `adc_mv * (R1+R2) / R2` is more accurate than the old
   `adc_mv * ((R1+R2)/R2)` which truncated the multiplier from 3.034 to 3.
   At 1100 mV ADC reading, the old formula gives 3300 mV while the correct
   value is ~3337 mV — a 37 mV error that shifts battery percentage by ~2%.

2. **Bounds guards** — verifies the early-return guards added to
   `battery_get_percentage` so that above-max and below-min voltages return
   immediately (100% and 0% respectively) without falling through to the
   interpolation loop, which previously returned -ESPIPE (error) for those cases.

3. **Interpolation** — verifies linear interpolation between two table entries
   gives the expected result for mid-range voltages.

### test_storage_flush.c — F4 fixes

Tests the flush-boundary logic in `write_to_storage` (transport.c):

- **Clean restart after flush**: after flushing a full 440-byte batch buffer,
  the next Opus packet is placed starting at `buffer_offset = 0` (not at the
  old `buffer_offset` value). The old code set `buffer_offset = packet_size`,
  meaning bytes `[packet_size .. old_offset-1]` remained stale from the
  previous batch and would be included in the next flush — producing garbled
  Opus frames in the stored file.

- **Exact-fill flush**: when `buffer_offset + packet_size == MAX_WRITE_SIZE - 1`
  exactly, the buffer is flushed and offset reset to 0.

- **Stale-byte regression test**: the old code is also compiled and asserted
  to exhibit the stale-byte bug, confirming the test catches what was wrong.

## Running

```bash
cd omi/firmware/host_tests
bash run.sh
```

Requires: `cc` (gcc or clang) with AddressSanitizer support.
The script compiles with `-fsanitize=address,undefined` for extra safety.

## What is NOT verified

All fixes are **not verified on physical nRF5340 hardware**.
In particular:
- F1 (watchdog feed timing) requires actual LFS GC timing on a real SD card.
- F2 (BT settle work) requires BLE pairing with a real phone.
- F3 (connection mutex) requires concurrent disconnect/pusher races.
- F5 (voltage divider) requires a calibrated bench supply on the ADC input.
- F6e (mic cooperative teardown) requires dmic_trigger timing on real hardware.
