#!/bin/bash
# Copyright (c) 2026 Marc Allgeier (fidpa)
# SPDX-License-Identifier: MIT
# https://github.com/fidpa/bash-production-toolkit
#
# Tests for install.sh and for the installation described in docs/SETUP.md:
# both put the libraries under <prefix>/src. Everything is written to a
# temporary directory, HOME included.
#
# Usage:
#   bash tests/test-install.sh
#
# Exit codes: 0 all passed, 1 an assertion failed or the setup did

set -uo pipefail

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "${TESTS_DIR}/.." && pwd)"
SYSTEM_DIR="/usr/local/lib/bash-production-toolkit"

source "${TESTS_DIR}/lib/assert.sh"

WORK_DIR=$(mktemp -d) || exit 1
trap 'rm -rf -- "${WORK_DIR:?}"' EXIT
export HOME="${WORK_DIR}/home"
mkdir "$HOME" || exit 1

install_to() {
    "${ROOT}/install.sh" --prefix "$1" --skip-completion 2>&1
}

echo "== install.sh --prefix =="
prefix="${WORK_DIR}/fresh dir"
output=$(install_to "$prefix")
assert_rc 0 "$?" "install.sh succeeds"
assert_eq "" "$(diff -r "${ROOT}/src" "${prefix}/src" 2>&1)" "the libraries are under <prefix>/src"
assert_eq "" "$(grep WARNING <<<"$output")" "a new directory causes no warning"
# shellcheck disable=SC2016  # Expanded by the inner shell
loaded=$(bash -c 'source "$1/init.sh" && source "${BASH_TOOLKIT_LIB}/foundation/logging.sh" &&
    declare -F log_info' _ "$prefix" 2>&1)
assert_eq "log_info" "$loaded" "a library loads through init.sh"
assert_eq "" "$(ls -A "$HOME")" "HOME stays empty"

echo "== libraries directly under the prefix =="
prefix="${WORK_DIR}/flat"
mkdir -p "${prefix}/foundation" "${prefix}/utilities" || exit 1
echo "# old copy" >"${prefix}/foundation/logging.sh"
echo "# not from the toolkit" >"${prefix}/utilities/own.sh"
output=$(install_to "$prefix")
assert_rc 0 "$?" "install.sh succeeds"
assert_contains "$output" "${prefix}/foundation" "the old copy is reported"
assert_eq "" "$(grep -F "${prefix}/utilities" <<<"$output")" "a directory without toolkit files is not"
assert_eq "# old copy" "$(cat "${prefix}/foundation/logging.sh")" "the old copy is left alone"
assert_eq "" "$(diff -r "${ROOT}/src" "${prefix}/src" 2>&1)" "the libraries are under <prefix>/src"

prefix="${WORK_DIR}/linked"
mkdir "$prefix" && ln -s src/foundation "${prefix}/foundation" || exit 1
output=$(install_to "$prefix")
assert_rc 0 "$?" "install.sh succeeds next to a link"
assert_eq "" "$(grep WARNING <<<"$output")" "a link to the installed libraries is no second copy"

echo "== init.sh cannot be written =="
prefix="${WORK_DIR}/blocked"
mkdir -p "${prefix}/init.sh" || exit 1
output=$(install_to "$prefix")
assert_rc 1 "$?" "install.sh fails"
assert_eq "" "$(grep 'Installation complete' <<<"$output")" "and reports no success"

echo "== docs/SETUP.md, system-wide installation =="
# The commands run as documented, with the target moved and without sudo
target="${WORK_DIR}/system"
commands=$(awk '
    /^### Option 3/     { section = 1; next }
    section && /^#/ && !block { exit }
    section && /^```/   { if (block) exit; block = 1; next }
    block
' "${ROOT}/docs/SETUP.md")
assert_contains "$commands" "$SYSTEM_DIR" "the commands were found"
if grep -qE '(^|[^[:alnum:]_.])/[[:alnum:]]' <<<"${commands//"$SYSTEM_DIR"/}"; then
    _assert_fail "the commands name no other absolute path" "$commands"
else
    commands=${commands//"$SYSTEM_DIR"/"'$target'"}
    (cd "$ROOT" && umask 077 && bash -euc "${commands//sudo /}") >/dev/null 2>&1
    assert_rc 0 "$?" "the commands succeed"
    assert_eq "" "$(diff -r "${ROOT}/src" "${target}/src" 2>&1)" "the libraries are under <prefix>/src"
    assert_eq "" "$(find "$target" ! -perm -o=r 2>&1)" "everyone can read the files, whatever the umask"
    assert_eq "" "$(find "$target" -type d ! -perm -o=x 2>&1)" "and enter the directories"
fi

echo "== docs/SETUP.md, paths into the system-wide installation =="
count=0
while IFS= read -r path; do
    count=$((count + 1))
    [[ -f "${path/#"$SYSTEM_DIR"/"$target"}/foundation/logging.sh" ]]
    assert_rc 0 "$?" "TOOLKIT=${path} holds the libraries"
done < <(sed -nE 's/^TOOLKIT="?([^"]*)"?$/\1/p' "${ROOT}/docs/SETUP.md" | grep -F "$SYSTEM_DIR")
assert_in_range "$count" 2 99 "the paths were found"

assert_summary
