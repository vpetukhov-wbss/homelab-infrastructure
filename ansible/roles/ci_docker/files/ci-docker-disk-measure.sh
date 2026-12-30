#!/bin/bash
# Measures the CI data root for the homelab-check drop-in (role ci_docker). PLANNED, NOT YET APPLIED.
# Run by homelab-ci-disk.service (its own cgroup, so it outlives no check and is not killed with
# one). Read-only on the tree: du does not follow symlinks. Writes "<epoch> <bytes>" atomically.
# Required environment: CI_DATA_ROOT, CI_STATE_DIR.
set -Eeuo pipefail
usage() { echo "usage: $0 [--help]  (configured by CI_DATA_ROOT and CI_STATE_DIR)"; }
case "${1:-}" in -h|--help) usage; exit 0 ;; "") ;; *) usage >&2; exit 2 ;; esac
: "${CI_DATA_ROOT:?}" "${CI_STATE_DIR:?}"
[ -d "$CI_DATA_ROOT" ] || { echo "no data root $CI_DATA_ROOT" >&2; exit 1; }
bytes=$(du -sx -B1 -- "$CI_DATA_ROOT" 2>/dev/null | awk '{ print $1 }' || true)
[[ "$bytes" =~ ^[0-9]+$ ]] || { echo "du gave no size for $CI_DATA_ROOT" >&2; exit 1; }
tmp=$(mktemp -- "$CI_STATE_DIR/ci-disk.XXXXXX")
trap 'rm -f -- "$tmp"' EXIT
echo "$(date +%s) $bytes" > "$tmp"
chmod 0644 "$tmp"
mv -f -- "$tmp" "$CI_STATE_DIR/ci-disk"
