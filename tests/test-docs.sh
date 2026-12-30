#!/bin/bash
# Copyright (c) 2025 Marc Allgeier (fidpa)
# SPDX-License-Identifier: MIT
# https://github.com/fidpa/bash-production-toolkit
#
# Tests for the documentation: the functions listed in src/README.md and under
# "Key Functions" in src/*/README.md exist, links between the pages lead to an
# existing file and heading, and library versions match the source.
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

# defines <library file> <function>
defines() {
    grep -qE "^(declare -F $2 >/dev/null +\|\| )?$2\(\)" "$1"
}

# Prints "library.sh function" for each function in the library tables of a page
tabled_functions() {
    awk -F'|' '
        match($2, /\[[a-z-]+\.sh\]/) {
            library = substr($2, RSTART + 1, RLENGTH - 2)
            while (match($4, /[a-z_]+\(\)/)) {
                print library, substr($4, RSTART, RLENGTH - 2)
                $4 = substr($4, RSTART + RLENGTH)
            }
        }
    ' "$1"
}

# Prints the target of each relative link outside code blocks
relative_links() {
    awk '/^```/ { code = !code; next } !code' "$1" |
        grep -oE '\]\([^)[:space:]]+\)' | sed -E 's/^\]\(//; s/\)$//' | grep -vE '^[a-z]+:'
}

# Prints the anchors of a page: explicit ones, and those GitHub derives from headings
anchors() {
    awk '/^```/ { code = !code; next } !code' "$1" | LC_ALL=C sed -nE '
        s/^<a id="([^"]+)"><\/a>$/\1/p
        /^#+ / { s/^#+ +//; s/[^A-Za-z0-9 _-]//g; y/ABCDEFGHIJKLMNOPQRSTUVWXYZ /abcdefghijklmnopqrstuvwxyz-/; p; }
    '
}

echo "== functions listed in src/README.md exist =="
count=0
missing=""
while read -r library function; do
    count=$((count + 1))
    defines "$(echo "${ROOT}"/src/*/"${library}")" "$function" || missing+="${library}:${function} "
done < <(tabled_functions "${ROOT}/src/README.md")
assert_eq "" "$missing" "none is missing"
assert_in_range "$count" 10 999 "the tables were found"

echo "== functions listed in src/*/README.md exist =="
for readme in "${ROOT}"/src/*/README.md; do
    dir=$(dirname "$readme")
    count=0
    missing=""
    while read -r library function; do
        count=$((count + 1))
        defines "${dir}/${library}" "$function" || missing+="${library}:${function} "
    done < <(listed_functions "$readme")
    assert_eq "" "$missing" "$(basename "$dir"): none is missing"
    assert_in_range "$count" 5 999 "$(basename "$dir"): the list was found"
done

echo "== links between the pages =="
count=0
broken=""
for page in "${ROOT}"/{README,CHANGELOG,CONTRIBUTING,CODE_OF_CONDUCT,SECURITY}.md "${ROOT}"/docs/*.md "${ROOT}"/docs/*/*.md "${ROOT}"/src/*.md \
    "${ROOT}"/src/*/*.md "${ROOT}"/examples/*.md; do
    while IFS= read -r link; do
        count=$((count + 1))
        file="$page"
        [[ "$link" == "#"* ]] || file="$(dirname "$page")/${link%%#*}"
        if [[ ! -e "$file" ]]; then
            broken+="${page#"${ROOT}/"}: ${link}"$'\n'
        elif [[ "$link" == *"#"* ]] && ! grep -qxF -- "${link#*#}" <<<"$(anchors "$file")"; then
            broken+="${page#"${ROOT}/"}: ${link}"$'\n'
        fi
    done < <(relative_links "$page")
done
assert_eq "" "$broken" "every link has its target"
assert_in_range "$count" 100 9999 "the links were found"

echo "== versions in docs/README.md match the source =="
for file in "${ROOT}"/src/*/*.sh; do
    version=$(grep -m1 -oE '^# Version: [0-9.]+' "$file" | cut -d' ' -f3)
    name=$(basename "$file")
    documented=$(grep -E "[─ ]${name} " "${ROOT}/docs/README.md" | grep -oE '\(v[0-9.]+\)')
    assert_eq "(v${version})" "$documented" "$name"
done

assert_summary
