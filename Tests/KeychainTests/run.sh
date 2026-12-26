#!/usr/bin/env bash
# Offline Keychain prompt/signing tests. Never reads live Keychain credentials.
set -euo pipefail

root="$(cd "$(dirname "$0")/../.." && pwd -P)"
cd "$root"

find_swiftc() {
  if [[ -n "${SWIFTC:-}" && -x "${SWIFTC}" ]]; then
    printf '%s\n' "${SWIFTC}"
    return 0
  fi
  local candidates=(
    "$root/../.tools/swift/usr/bin/swiftc"
    "$root/.tools/swift/usr/bin/swiftc"
  )
  local candidate
  for candidate in "${candidates[@]}"; do
    if [[ -x "$candidate" ]]; then
      printf '%s\n' "$candidate"
      return 0
    fi
  done
  command -v swiftc || {
    echo "FAIL swiftc not found (set SWIFTC to your Swift toolchain)" >&2
    return 1
  }
}

swiftc_bin="$(find_swiftc)"
tmp="$(mktemp -d "${TMPDIR:-/tmp}/windwake-keychain-tests.XXXXXX")"
trap 'rm -rf "$tmp"' EXIT

swift_flags=(-swift-version 6)
if [[ "$(uname -s)" == "Linux" ]]; then
  swift_flags+=(-Xlinker --allow-shlib-undefined)
fi

"$swiftc_bin" -swift-version 6 -parse-as-library -emit-module -emit-object \
  -module-name OpenfallCore Tests/KeychainTests/Stubs.swift \
  -o "$tmp/OpenfallCore.o" \
  -emit-module-path "$tmp/OpenfallCore.swiftmodule"

"$swiftc_bin" "${swift_flags[@]}" -I "$tmp" \
  Sources/Openfall/ProviderStorage.swift \
  Tests/KeychainTests/KeychainAccessTests.swift \
  "$tmp/OpenfallCore.o" \
  -o "$tmp/keychain-access-tests"

"$tmp/keychain-access-tests"

python3 Tests/KeychainTests/test_keychain_static.py
python3 Tests/KeychainTests/test_build_signing.py

bash -n scripts/build-app.sh

# Existing offline packaging/privacy invariants must remain green with stable signing.
if [[ -x scripts/check-packaging-offline.sh ]]; then
  scripts/check-packaging-offline.sh >/dev/null
  echo "PASS existing check-packaging-offline.sh"
fi
if [[ -x scripts/check-privacy.sh ]]; then
  scripts/check-privacy.sh >/dev/null
  echo "PASS existing check-privacy.sh"
fi

echo "PASS Keychain offline checks"
