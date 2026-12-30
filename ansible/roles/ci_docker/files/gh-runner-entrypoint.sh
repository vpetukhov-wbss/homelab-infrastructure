#!/bin/bash
# Managed by Ansible (homelab), role ci_docker. Entry point of a GitHub runner container.
# The registration is in the volume at /state (written by the registration play); the runner reads it
# from its own directory, so it is copied there before every start.
set -euo pipefail
cd /home/runner
for f in .runner .credentials .credentials_rsaparams; do
  if [ ! -f "/state/$f" ]; then
    echo "not registered: /state/$f is missing (playbooks/github-runner-register.yml)" >&2
    exit 1
  fi
  cp "/state/$f" "$f"
done
# GitHub's service migration writes these; present only after it.
for f in .runner_migrated .credentials_migrated; do
  if [ -f "/state/$f" ]; then cp "/state/$f" "$f"; fi
done
# The daemon creates the work volume as its root: the runner user must own it.
[ -w "${HOMELAB_WORK:?}" ] || sudo -n chown 1001:1001 "$HOMELAB_WORK"
exec ./run.sh
