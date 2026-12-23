#!/bin/sh
# Tests the core logic with plain Swift (macOS or Linux, no Xcode project needed).
set -e
cd "$(dirname "$0")"
swiftc -o /tmp/core_test ../Madtermometer/Core/*.swift core/main.swift && /tmp/core_test
swiftc -o /tmp/sim_test ../Madtermometer/Core/*.swift sim/main.swift && /tmp/sim_test | tail -1
# The Bluetooth layer against a CoreBluetooth stand-in (Linux only; macOS has the real one).
if [ "$(uname)" = "Linux" ]; then
  mkdir -p /tmp/cbmod
  swiftc -emit-module -emit-library -module-name CoreBluetooth -o /tmp/cbmod/libCoreBluetooth.so \
    -emit-module-path /tmp/cbmod/CoreBluetooth.swiftmodule ble/CoreBluetoothStub.swift
  swiftc -I /tmp/cbmod -L /tmp/cbmod -lCoreBluetooth -o /tmp/ble_test ../Madtermometer/Core/*.swift \
    ../Madtermometer/Platform/BluetoothBase.swift ../Madtermometer/Platform/BluetoothAccess.swift ble/main.swift
  LD_LIBRARY_PATH=/tmp/cbmod /tmp/ble_test
fi
