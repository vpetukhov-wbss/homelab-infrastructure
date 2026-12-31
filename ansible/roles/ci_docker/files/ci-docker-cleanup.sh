#!/bin/bash
# Cleanup of the CI account's rootless Docker daemon (role ci_docker). PLANNED, NOT YET APPLIED.
# Runs from a user-level systemd timer INSIDE the CI user manager, never as root: the daemon it
# talks to is DOCKER_HOST of that account. Selection rules, all deliberately narrow:
#   always : dangling images, build cache beyond a keep size (never `-a`, never `--volumes`)
#   idle   : (no container but the runner is running) also stopped containers, unused networks
#            and dangling volumes, except the protected volumes and the runner container.
# Required environment (set by the unit): CI_RUNNER_NAME, CI_PROTECTED_VOLUMES (space separated),
# CI_BUILD_CACHE_KEEP. Optional: CI_EXTRA_RUNNERS (more runner containers, the GitHub ones, space
# separated: they are treated like the runner), CI_DRY_RUN=1 prints what would be removed.
set -Eeuo pipefail

usage() { echo "usage: $0 [--help]  (configured by CI_RUNNER_NAME, CI_PROTECTED_VOLUMES, CI_BUILD_CACHE_KEEP)"; }
case "${1:-}" in -h|--help) usage; exit 0 ;; "") ;; *) usage >&2; exit 2 ;; esac

: "${CI_RUNNER_NAME:?}" "${CI_PROTECTED_VOLUMES:?}" "${CI_BUILD_CACHE_KEEP:?}"
[[ "$CI_RUNNER_NAME" =~ ^[A-Za-z0-9_.-]+$ ]] || { echo "bad CI_RUNNER_NAME" >&2; exit 2; }
CI_EXTRA_RUNNERS="${CI_EXTRA_RUNNERS:-}"
[[ "$CI_EXTRA_RUNNERS" =~ ^[A-Za-z0-9_.\ -]*$ ]] || { echo "bad CI_EXTRA_RUNNERS" >&2; exit 2; }
is_runner() { case " $CI_RUNNER_NAME $CI_EXTRA_RUNNERS " in *" $1 "*) return 0 ;; esac; return 1; }
[[ "$CI_BUILD_CACHE_KEEP" =~ ^[0-9]+[KMGkmg]?[Bb]?$ ]] || { echo "bad CI_BUILD_CACHE_KEEP" >&2; exit 2; }
[ "$(id -u)" != 0 ] || { echo "refusing to run as root: this cleans the CI account's daemon only" >&2; exit 2; }

dry="${CI_DRY_RUN:-0}"
run() { if [ "$dry" = 1 ]; then echo "DRY: docker $*"; else docker "$@"; fi; }

docker version --format '{{.Server.Version}}' >/dev/null   # fails loudly when the daemon is down

run image prune --force
run builder prune --force --keep-storage "$CI_BUILD_CACHE_KEEP"

# Idle = nothing running except the runner containers. Not atomic: a job can start between the
# test and a removal, so idleness is re-tested before each destructive group, and objects a
# starting job may have just created are left alone (networks and volumes younger than an hour).
idle() {
  running=$(docker ps --format '{{.Names}}' | while read -r n; do is_runner "$n" || printf '%s\n' "$n"; done)
  # A GitHub job runs inside its runner's own container: a Runner.Worker process there means busy.
  for r in $CI_EXTRA_RUNNERS; do
    if docker top "$r" 2>/dev/null | grep -q 'Runner\.Worker'; then running="$running $r"; fi
  done
  [ -z "$running" ]
}
busy() { echo "jobs running ($(echo "$running" | tr '\n' ' ')): skipping container, network and volume cleanup"; exit 0; }
min_age=3600

idle || busy

# Stopped containers other than the runner, one by one (`container prune` could take the
# runner if it happened to be stopped). A container that cannot be removed is not an error: it
# may have been started again meanwhile.
while read -r name; do
  [ -n "$name" ] || continue
  is_runner "$name" && continue
  run rm -- "$name" || echo "could not remove $name (started again?), skipped"
done < <(docker ps -a --filter status=exited --filter status=created --filter status=dead --format '{{.Names}}')

# Unused user-defined networks older than an hour (Docker refuses the predefined ones and
# networks in use).
idle || busy
run network prune --force --filter "until=${min_age}s"

# Dangling volumes, except the protected names and anything created within the last hour.
now=$(date +%s)
while read -r vol; do
  [ -n "$vol" ] || continue
  case " $CI_PROTECTED_VOLUMES " in *" $vol "*) continue ;; esac
  created=$(docker volume inspect --format '{{.CreatedAt}}' -- "$vol" 2>/dev/null || true)
  # An unreadable age is never "old": a volume of unknown age may belong to a job that just started.
  # (`date -d ""` means midnight today and succeeds, so an empty answer is refused first.)
  { [ -n "$created" ] && created_s=$(date -d "$created" +%s 2>/dev/null); } || { echo "volume $vol: creation time unreadable, skipped"; continue; }
  [ $((now - created_s)) -ge "$min_age" ] || { echo "volume $vol is younger than ${min_age}s, skipped"; continue; }
  idle || busy
  run volume rm -- "$vol" || echo "could not remove volume $vol, skipped"
done < <(docker volume ls --quiet --filter dangling=true)
