#!/bin/bash
# Offline test of files/ci-docker-cleanup.sh against a stubbed `docker`: checks what it removes
# and, above all, what it never touches (the runner, the protected volumes, -a, --volumes).
# Usage: tests/test-cleanup.sh
# shellcheck disable=SC2016,SC2034  # the check bodies are single-quoted on purpose (eval'd)
set -Eeuo pipefail
[ "${1:-}" != "--help" ] || { sed -n '2,4p' "$0"; exit 0; }
here=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
mkdir -p "$work/bin"
cat > "$work/bin/docker" <<'STUB'
#!/bin/bash
# Logs every call; answers the listing calls from fixture files.
echo "$*" >> "$WORK/calls"
case "$1 $2" in
  "version --format") echo 29.4.2 ;;
  "ps --format") cat "$WORK/running" ;;
  "ps -a") cat "$WORK/stopped" ;;
  "top gh-runner-site") [ -f "$WORK/worker" ] && echo "1001 42 /home/runner/bin/Runner.Worker spawnclient 1 2" ;;
  "volume ls") cat "$WORK/dangling" ;;
  "volume inspect") case "${@: -1}" in
                      young1) date -u -d '10 minutes ago' +%Y-%m-%dT%H:%M:%SZ ;;
                      garbage1) echo "not-a-time" ;;
                      empty1) echo "" ;;
                      *) echo 2024-01-01T00:00:00Z ;;
                    esac ;;
esac
exit 0
STUB
chmod +x "$work/bin/docker"
export WORK="$work" PATH="$work/bin:$PATH"
export CI_RUNNER_NAME=ci-runner CI_PROTECTED_VOLUMES="ci-nuget ci-runner-data" CI_BUILD_CACHE_KEEP=2GB
fail=0
check() { if eval "$2"; then echo "ok   $1"; else echo "FAIL $1"; fail=1; fi; }
reset() { : > "$work/calls"; printf '%s\n' "$1" > "$work/running"; printf '%s\n' "$2" > "$work/stopped"; printf '%s\n' "$3" > "$work/dangling"; }

# Idle: only the runner runs; two stopped job containers and the runner's own entry listed as stopped.
reset "ci-runner" $'job-1\njob-2\nci-runner' $'ci-nuget\nci-runner-data\nanon123'
bash "$here/files/ci-docker-cleanup.sh"
check "dangling images and build cache with a keep size" 'grep -qx "image prune --force" "$work/calls" && grep -qx "builder prune --force --keep-storage 2GB" "$work/calls"'
check "stopped job containers removed" 'grep -qx "rm -- job-1" "$work/calls" && grep -qx "rm -- job-2" "$work/calls"'
check "the runner container is never removed" '! grep -q "rm -- ci-runner" "$work/calls"'
check "unprotected dangling volume removed" 'grep -qx "volume rm -- anon123" "$work/calls"'
check "protected volumes never removed" '! grep -Eq "volume rm -- (ci-nuget|ci-runner-data)" "$work/calls"'
check "networks pruned, only those older than an hour" 'grep -qx "network prune --force --filter until=3600s" "$work/calls"'
check "never -a, --all or --volumes on a prune or removal" '! grep -E "^(image|builder|network|volume|rm) " "$work/calls" | grep -Eq -- "(^| )(-a|-af|--all|--volumes)( |$)"'
check "no container prune (it could take the runner)" '! grep -q "container prune" "$work/calls"'

# A volume created minutes ago may belong to a job that is just starting: left alone.
reset "ci-runner" "" $'young1\nanon123'
bash "$here/files/ci-docker-cleanup.sh"
check "a young dangling volume is skipped, an old one removed" '! grep -qx "volume rm -- young1" "$work/calls" && grep -qx "volume rm -- anon123" "$work/calls"'

# A volume whose creation time cannot be read is of unknown age: never removed (it may belong to
# a job that has just started). `date -d ""` succeeds, so the empty answer is its own case.
reset "ci-runner" "" $'garbage1\nempty1\nanon123'
bash "$here/files/ci-docker-cleanup.sh"
check "unreadable or empty creation time: volume kept, an old one removed" '! grep -qx "volume rm -- garbage1" "$work/calls" && ! grep -qx "volume rm -- empty1" "$work/calls" && grep -qx "volume rm -- anon123" "$work/calls"'

# Busy: a job container runs: only images and build cache are touched.
reset $'ci-runner\njob-9' $'job-1' $'anon123'
bash "$here/files/ci-docker-cleanup.sh"
check "busy: images and cache still pruned" 'grep -qx "image prune --force" "$work/calls"'
check "busy: no container, network or volume removal" '! grep -Eq "^(rm|network prune|volume rm)" "$work/calls"'

# Dry run prints and calls nothing destructive.
reset "ci-runner" "job-1" "anon123"
out=$(CI_DRY_RUN=1 bash "$here/files/ci-docker-cleanup.sh")
check "dry run changes nothing" '! grep -Eq "^(image|builder|rm|network|volume rm)" "$work/calls" && grep -q "DRY: docker rm -- job-1" <<<"$out"'

# GitHub runner containers are runners too: running ones do not block the idle cleanup, stopped ones stay.
export CI_EXTRA_RUNNERS="gh-runner-site"
reset $'ci-runner\ngh-runner-site' $'job-1\ngh-runner-site' $'ci-nuget\nci-runner-data\nanon123'
bash "$here/files/ci-docker-cleanup.sh" >"$work/out" 2>&1
check "idle with only runner containers running" 'grep -q "rm -- job-1" "$work/calls"'
check "a stopped GitHub runner container is never removed" '! grep -q "rm -- gh-runner-site" "$work/calls"'
: > "$work/worker"
reset $'ci-runner\ngh-runner-site' "job-1" "anon123"
bash "$here/files/ci-docker-cleanup.sh" >"$work/out" 2>&1
check "a GitHub job inside the runner container means busy" '! grep -Eq "^(rm|network prune|volume rm)" "$work/calls"'
rm -f "$work/worker"
export CI_EXTRA_RUNNERS=""
check "refuses a bad extra runner name" '! CI_EXTRA_RUNNERS="a;b" bash "$here/files/ci-docker-cleanup.sh" 2>/dev/null'

# A job that starts after the first idle test: the later groups re-test and stop.
reset "ci-runner" "job-1" "anon123"
cat > "$work/bin/docker" <<'STUB2'
#!/bin/bash
echo "$*" >> "$WORK/calls"
case "$1 $2" in
  "version --format") echo 29.4.2 ;;
  "ps --format") n=$(cat "$WORK/n" 2>/dev/null || echo 0); echo $((n + 1)) > "$WORK/n"
                 if [ "$n" -ge 1 ]; then printf 'ci-runner\njob-late\n'; else echo ci-runner; fi ;;
  "ps -a") cat "$WORK/stopped" ;;
  "volume ls") cat "$WORK/dangling" ;;
  "volume inspect") echo 2024-01-01T00:00:00Z ;;
esac
exit 0
STUB2
rm -f "$work/n"
bash "$here/files/ci-docker-cleanup.sh"
check "a job started after the first test: no network prune and no volume removal" '! grep -Eq "^(network prune|volume rm)" "$work/calls"'

# Refusals.
check "refuses a bad runner name" '! CI_RUNNER_NAME="a b" bash "$here/files/ci-docker-cleanup.sh" 2>/dev/null'
check "refuses an unset keep size" '! env -u CI_BUILD_CACHE_KEEP bash "$here/files/ci-docker-cleanup.sh" 2>/dev/null'
# The refusal to run as root is tested with a stubbed `id` (the test itself may run as any uid).
printf '#!/bin/sh\n[ "$1" = -u ] && echo 0 || /usr/bin/id "$@"\n' > "$work/bin/id"; chmod +x "$work/bin/id"
: > "$work/calls"
rc=0; bash "$here/files/ci-docker-cleanup.sh" 2>/dev/null || rc=$?
check "refuses to run as root (exit 2) before touching docker" '[ "$rc" = 2 ] && [ ! -s "$work/calls" ]'
rm -f "$work/bin/id"
check "--help works" 'bash "$here/files/ci-docker-cleanup.sh" --help | grep -q usage'
exit "$fail"
