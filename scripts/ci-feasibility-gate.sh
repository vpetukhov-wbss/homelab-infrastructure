#!/usr/bin/env bash
# Gate 0.0 of plan M10 (planned): do the official Node 24 and .NET 10 images run on this CPU
# (node3: Core 2 E8400, no SSE4.2, POPCNT or AVX)? Throwaway containers on the root Docker
# daemon, one at a time, bounded to 1 GB and 1 CPU, named gate00-*. It pulls an image only when
# it is absent and removes what it pulled, and every container, in every case.
# Exit status 0 only if every probe passed. Exit code 132 inside a container is SIGILL.
set -Eeuo pipefail

if [ "${1:-}" = "--help" ] || [ "${1:-}" = "-h" ]; then
  cat <<'USAGE'
Usage: sudo scripts/ci-feasibility-gate.sh        (run it ON the node, as root or in the docker group)
Plan M10 gate 0.0. Runs the official Node 24 and .NET 10 SDK images in throwaway containers (1 GB,
1 CPU, no capabilities) and reports whether each starts and runs a small workload on this CPU.
Pulls ~1 GB of images when they are absent and removes only what it pulled. Environment
overrides: NODE_IMAGE, DOTNET_IMAGE, NODE_PROBE, DOTNET_PROBE. Exit 0 = every probe passed.
USAGE
  exit 0
fi

NODE_IMAGE=${NODE_IMAGE:-node:24-bookworm-slim}
DOTNET_IMAGE=${DOTNET_IMAGE:-mcr.microsoft.com/dotnet/sdk:10.0}
NODE_PROBE=${NODE_PROBE:-'node --version && node -p "process.versions.v8" && node -e "let s=0;for(let i=0;i<3e7;i++)s+=i%7;console.log(\"loop\",s);const z=require(\"zlib\");console.log(\"gzip\",z.gzipSync(Buffer.alloc(1e7,1)).length);console.log(\"wasm\",typeof WebAssembly.Module)"'}
DOTNET_PROBE=${DOTNET_PROBE:-'dotnet --info | head -n 12 && cd /tmp && dotnet new console -o p --no-restore >/dev/null && cd p && time dotnet build -c Release -v q 2>&1 | tail -n 3 && dotnet bin/Release/*/p.dll'}
LIMITS=(--memory=1g --memory-swap=1g --cpus=1 --pids-limit=512 --ulimit core=0 --cap-drop=ALL --security-opt=no-new-privileges)

pulled=()
failed=0
# shellcheck disable=SC2329  # runs from the EXIT trap
cleanup() {
  local c
  for c in $(docker ps -aq --filter 'name=^gate00-'); do docker rm -f "$c" >/dev/null 2>&1 || true; done
  for img in "${pulled[@]:-}"; do [ -n "$img" ] && docker image rm "$img" >/dev/null 2>&1 || true; done
}
trap cleanup EXIT

echo "== host"
grep -m1 'model name' /proc/cpuinfo || true
for f in sse4_1 sse4_2 popcnt avx avx2; do
  if grep -m1 -qw "$f" /proc/cpuinfo; then echo "cpu flag $f: yes"; else echo "cpu flag $f: NO"; fi
done
free -m | sed -n 2p

probe() { # probe LABEL IMAGE COMMAND [docker run args...]
  local label=$1 image=$2 cmd=$3; shift 3
  local rc=0
  if ! docker image inspect "$image" >/dev/null 2>&1; then
    echo "== pulling $image"
    docker pull -q "$image" >/dev/null
    pulled+=("$image")
  fi
  echo "== $label ($image)"
  docker run --rm --name "gate00-$label" "${LIMITS[@]}" --tmpfs /tmp:exec,size=512m -e HOME=/tmp \
    -e DOTNET_CLI_TELEMETRY_OPTOUT=1 -e DOTNET_NOLOGO=1 -e DOTNET_SKIP_FIRST_TIME_EXPERIENCE=1 "$@" \
    "$image" bash -c "$cmd" || rc=$?
  if [ "$rc" -eq 0 ]; then echo "RESULT $label: PASS"; else echo "RESULT $label: FAIL (exit $rc$([ "$rc" -eq 132 ] && echo ', SIGILL: unsupported instruction'))"; failed=1; fi
}

probe node "$NODE_IMAGE" "$NODE_PROBE" --network=none
probe dotnet "$DOTNET_IMAGE" "$DOTNET_PROBE"

echo "== left behind (must be empty)"
docker ps -aq --filter 'name=^gate00-'
exit "$failed"
