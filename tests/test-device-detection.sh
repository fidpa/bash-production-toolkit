#!/bin/bash
# Copyright (c) 2025 Marc Allgeier (fidpa)
# SPDX-License-Identifier: MIT
# https://github.com/fidpa/bash-production-toolkit
#
# Tests for src/utilities/device-detection.sh: arguments of on_device and
# not_on_device, mappings from register_device, and what counts as a Raspberry Pi.
#
# Usage:
#   bash tests/test-device-detection.sh

set -uo pipefail

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

source "${TESTS_DIR}/lib/assert.sh"
unset DEVICE_OVERRIDE
# No config file: only registrations and the hostname take part
export DEVICE_CONFIG_FILE=/nonexistent
source "${TESTS_DIR}/../src/utilities/device-detection.sh"

hostname() { echo "prod-db-01"; }

echo "== register_device =="
detect_device >/dev/null
register_device "prod-db-*" "database"
register_device "prod-*" "production"
register_device "web-*" "webserver"
assert_eq "database" "$(detect_device)" "the first matching pattern wins, a cached result does not"
register_device "prod-db-*" "db"
assert_eq "db" "$(detect_device)" "registering a pattern again replaces its device"
hostname() { echo "gateway"; }
_DETECTED_DEVICE=""
assert_eq "router" "$(detect_device)" "without a match the built-in patterns apply"
DEVICE_OVERRIDE=forced
hostname() { echo "prod-1"; }
assert_eq "forced" "$(detect_device)" "DEVICE_OVERRIDE goes first"

DEVICE_OVERRIDE=""

echo "== hostnames of a Raspberry Pi =="
_detect_by_ip() { _DETECTED_DEVICE="by-ip"; }
_DEVICE_MODEL_FILE=$(mktemp)
trap 'rm -f "$_DEVICE_MODEL_FILE" "$DEVICE_CONFIG_FILE"' EXIT
hostname() { echo "$NAME"; }
device_of() { NAME="$1"; _DETECTED_DEVICE=""; detect_device; }
for NAME in pi pi4 my-pi pi-hole rpi raspi4 raspberrypi; do
    assert_eq "raspberry-pi" "$(device_of "$NAME")" "$NAME"
done
for NAME in api01 pipeline capital homepi; do
    assert_eq "by-ip" "$(device_of "$NAME")" "$NAME is not one"
done
assert_eq "desktop" "$(device_of api-desktop)" "the other patterns still apply"
printf 'Raspberry Pi 5 Model B Rev 1.0\0' >"$_DEVICE_MODEL_FILE"
assert_eq "raspberry-pi" "$(device_of homepi)" "homepi is one if the hardware says so"
assert_eq "by-ip" "$(device_of kiosk)" "the hardware alone does not decide"

echo "== resetting the cache under set -u =="
unset _DETECTED_DEVICE _DETECTED_ARCH
assert_eq "by-ip" "$(NAME=kiosk detect_device 2>&1)" "unset _DETECTED_DEVICE works"
assert_eq "yes" "$([[ -n "$(get_device_architecture 2>/dev/null)" ]] && echo yes)" "unset _DETECTED_ARCH works"

echo "== config file that yq cannot read =="
DEVICE_CONFIG_FILE=$(mktemp)
yq() { echo "Error: bad file" >&2; return 1; }
output=$(device_of kiosk 2>&1 >/dev/null)
assert_contains "$output" "cannot read ${DEVICE_CONFIG_FILE}" "is reported"
assert_eq "by-ip" "$(device_of kiosk 2>/dev/null)" "detection goes on without it"
yq() { echo "my-server"; }
assert_eq "my-server" "$(device_of kiosk)" "a match in the file is used"
unset -f yq

DEVICE_OVERRIDE=forced
_DETECTED_DEVICE=""

echo "== on_device and not_on_device pass arguments unchanged =="
# shellcheck disable=SC2016  # Must arrive as text
arguments=("a  b" '$(echo injected)' "c; echo injected" "*")
expected=$(printf '[%s]\n' "${arguments[@]}")
assert_eq "$expected" "$(on_device forced printf '[%s]\n' "${arguments[@]}")" "on_device"
assert_eq "$expected" "$(not_on_device other printf '[%s]\n' "${arguments[@]}")" "not_on_device"
assert_eq "" "$(on_device other echo x)" "on_device skips another device"
assert_eq "" "$(not_on_device forced echo x)" "not_on_device skips the excluded device"
fail_7() { return 7; }
on_device forced fail_7
assert_rc 7 "$?" "a function can be passed, its exit code is returned"

assert_summary
