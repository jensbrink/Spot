#!/bin/sh
# Tests the core logic with plain Swift (macOS or Linux, no Xcode project needed).
set -e
cd "$(dirname "$0")"
swiftc -o /tmp/core_test ../Madtermometer/Core/*.swift core/main.swift && /tmp/core_test
swiftc -o /tmp/sim_test ../Madtermometer/Core/*.swift sim/main.swift && /tmp/sim_test | tail -1
