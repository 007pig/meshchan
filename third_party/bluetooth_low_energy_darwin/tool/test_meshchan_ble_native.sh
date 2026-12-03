#!/bin/sh
set -eu

package_root=$(CDPATH= cd -- "$(dirname -- "$0")/.." && pwd)
source_dir="$package_root/darwin/bluetooth_low_energy_darwin/Sources/bluetooth_low_energy_darwin"
flutter_root=${MESHCHAN_FLUTTER_SDK:-/opt/homebrew/share/flutter}
framework_dir="$flutter_root/bin/cache/artifacts/engine/darwin-x64/FlutterMacOS.xcframework/macos-arm64_x86_64"
run_dir=$(mktemp -d "${TMPDIR:-/tmp}/meshchan-ble-swift.XXXXXX")
trap 'rm -rf "$run_dir"' EXIT
xcrun swiftc -module-cache-path "$run_dir/cache" -F "$framework_dir" \
  -framework FlutterMacOS -Xlinker -rpath -Xlinker "$framework_dir" \
  "$source_dir/MeshchanBleChannel.swift" "$source_dir/MeshchanBleState.swift" \
  "$source_dir/MeshchanBleCoreBluetooth.swift" "$package_root/tool/meshchan_ble_native_test.swift" \
  -o "$run_dir/meshchan_ble_native_test"
"$run_dir/meshchan_ble_native_test"
