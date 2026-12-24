#!/bin/bash
# Copyright (c) 2025 Marc Allgeier (fidpa)
# SPDX-License-Identifier: MIT
# https://github.com/fidpa/bash-production-toolkit
#
# Tests for src/foundation/error-handling.sh: which containers
# handle_docker_error removes. docker is replaced by a function.
#
# Usage:
#   bash tests/test-error-handling.sh

set -uo pipefail

TESTS_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"

source "${TESTS_DIR}/lib/assert.sh"
source "${TESTS_DIR}/../src/foundation/error-handling.sh"

CONTAINER_STATUS=""
CHANGES=""
docker() {
    case "$1" in
        ps)      echo web ;;
        inspect) echo "$CONTAINER_STATUS" ;;
        *)       CHANGES="${CHANGES}$*;" ;;
    esac
}

echo "== handle_docker_error =="
CONTAINER_STATUS=created
handle_docker_error web "not answering" >/dev/null 2>&1
assert_rc 20 "$?" "created: returns ERROR_DOCKER"
assert_eq "" "$CHANGES" "created: the container is left alone"

CONTAINER_STATUS=dead
handle_docker_error web "not answering" >/dev/null 2>&1
assert_eq "rm web;" "$CHANGES" "dead: the container is removed"

assert_summary
