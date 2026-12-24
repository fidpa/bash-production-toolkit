#!/bin/bash
# Copyright (c) 2025 Marc Allgeier (fidpa)
# SPDX-License-Identifier: MIT
# https://github.com/fidpa/bash-production-toolkit
#
# Tests for the documentation: the functions listed under "Key Functions" in
# src/*/README.md exist, and library versions match the source.
#
# Usage:
#   bash tests/test-docs.sh

set -uo pipefail

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT="$(cd "${TESTS_DIR}/.." && pwd)"

source "${TESTS_DIR}/lib/assert.sh"

# Prints "library.sh function" for each line in a "Key Functions" block
listed_functions() {
    awk '
        /^### [a-z-]+\.sh/        { library = $2 }
        /^\*\*Key Functions\*\*/  { wanted = 1; next }
        /^```/                    { if (block) { block = 0; wanted = 0 } else if (wanted) block = 1; next }
        block && $1 ~ /^[a-z_]+$/ { print library, $1 }
    ' "$1"
}

echo "== functions listed in src/*/README.md exist =="
for readme in "${ROOT}"/src/*/README.md; do
    dir=$(dirname "$readme")
    count=0
    missing=""
    while read -r library function; do
        count=$((count + 1))
        grep -qE "^(declare -F ${function} >/dev/null +\|\| )?${function}\(\)" "${dir}/${library}" || missing+="${library}:${function} "
    done < <(listed_functions "$readme")
    assert_eq "" "$missing" "$(basename "$dir"): none is missing"
    assert_in_range "$count" 5 999 "$(basename "$dir"): the list was found"
done

echo "== versions in docs/README.md match the source =="
for file in "${ROOT}"/src/*/*.sh; do
    version=$(grep -m1 -oE '^# Version: [0-9.]+' "$file" | cut -d' ' -f3)
    name=$(basename "$file")
    documented=$(grep -E "[─ ]${name} " "${ROOT}/docs/README.md" | grep -oE '\(v[0-9.]+\)')
    assert_eq "(v${version})" "$documented" "$name"
done

assert_summary
