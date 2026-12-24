#!/bin/bash
# Copyright (c) 2025 Marc Allgeier (fidpa)
# SPDX-License-Identifier: MIT
# https://github.com/fidpa/bash-production-toolkit
#
# Tests for src/utilities/path-calculator.sh: relative input and .. in
# to_project_relative.
#
# Usage:
#   bash tests/test-path-calculator.sh

set -uo pipefail

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
LIBRARY="${TESTS_DIR}/../src/utilities/path-calculator.sh"

WORK_DIR=$(mktemp -d) || exit 1
trap 'rm -rf "$WORK_DIR"' EXIT

source "${TESTS_DIR}/lib/assert.sh"
unset PROJECT_ROOT

# In a child with a time limit: the search for the project root could loop
relative() {
    local dir="$1"
    shift
    # shellcheck disable=SC2016  # Expanded by the child
    (cd "$dir" && timeout 5 "$BASH" -c 'source "$1"; shift; to_project_relative "$@"' _ "$LIBRARY" "$@" 2>/dev/null)
}

mkdir -p "${WORK_DIR}/project/.git" "${WORK_DIR}/project/docs" "${WORK_DIR}/plain" "${WORK_DIR}/target"
ln -s "${WORK_DIR}/target" "${WORK_DIR}/project/link"

echo "== absolute path =="
assert_eq "docs/a.md" "$(relative / "${WORK_DIR}/project/docs/a.md")" "relative to the repository"
assert_eq "docs/a.md" "$(relative / "${WORK_DIR}/project/docs/a.md" "${WORK_DIR}/project/")" "relative to a given root"
assert_eq "link/a.md" "$(relative / "${WORK_DIR}/project/link/a.md")" "symlinks are kept"

echo "== relative path =="
relative "${WORK_DIR}/plain" docs/a.md
assert_rc 1 "$?" "outside a repository it fails instead of looping"
assert_eq "docs/a.md" "$(relative "${WORK_DIR}/project" docs/a.md)" "inside it is resolved against the current directory"

echo "== path that leaves the project =="
output=$(relative / /p/../etc/passwd /p)
assert_rc 1 "$?" "is refused"
assert_eq "" "$output" "without a result"
assert_eq "b.md" "$(relative / /p/docs/../b.md /p)" ".. inside the project is resolved"

assert_summary
