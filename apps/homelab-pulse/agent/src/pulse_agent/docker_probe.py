"""Inspect approved containers and Compose applications in the isolated local Docker producer."""

import argparse
import json
import re
import subprocess
import time
from concurrent.futures import ThreadPoolExecutor, wait
from datetime import datetime, timezone
from pathlib import Path

from .collectors import docker, site_containers
from .docker_stats import CONTAINER_ID, read_usage
from .snapshots import write_snapshot

ALIAS = docker.ALIAS
CONTAINER = re.compile(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,254}")
MAX_CONTAINERS = 8
PROBE_TIMEOUT_SECONDS = 2
DOCKER = "/usr/bin/docker"
FORMAT = (
    '{"name":{{json .Name}},"id":{{json .ID}},"state":{{json .State.Status}},'
    '"health":{{if .State.Health}}{{json .State.Health.Status}}{{else}}null{{end}},'
    '"restartCount":{{json .RestartCount}},"restartPolicy":{{json .HostConfig.RestartPolicy.Name}},'
    '"memoryLimitBytes":{{json .HostConfig.Memory}},"nanoCpus":{{json .HostConfig.NanoCPUs}},'
    '"cpuQuota":{{json .HostConfig.CPUQuota}},"cpuPeriod":{{json .HostConfig.CPUPeriod}}}'
)
VOLUME_FORMAT = FORMAT[:-1] + (
    ',"mounts":[{{$sep := ""}}{{range .Mounts}}{{if eq .Type "volume"}}'
    '{{$sep}}{"name":{{json .Name}},"rw":{{json .RW}}}{{$sep = ","}}{{end}}{{end}}]}'
)
MAX_INSPECT_BYTES = 64 * 1024
# A Compose project name; its members are found by the labels Compose puts on them.
PROJECT = re.compile(r"[a-z0-9][a-z0-9_-]{0,62}")
MAX_APPLICATIONS = 8
MAX_MEMBERS = 32
MEMBER_FORMAT = (
    '{"id":{{json .ID}},"state":{{json .State.Status}},"exitCode":{{json .State.ExitCode}},'
    '"health":{{if .State.Health}}{{json .State.Health.Status}}{{else}}null{{end}},'
    '"restartCount":{{json .RestartCount}},"restartPolicy":{{json .HostConfig.RestartPolicy.Name}}}'
)
# What the sites run in: only what the unprivileged agent needs to read the rest from the cgroups itself.
SITE_FORMAT = (
    '{"name":{{json .Name}},"id":{{json .ID}},"state":{{json .State.Status}},"startedAt":{{json .State.StartedAt}},'
    '"createdAt":{{json .Created}},"restartCount":{{json .RestartCount}},"memoryLimitBytes":{{json .HostConfig.Memory}},'
    '"nanoCpus":{{json .HostConfig.NanoCPUs}},"cpuQuota":{{json .HostConfig.CPUQuota}},"cpuPeriod":{{json .HostConfig.CPUPeriod}},'
    '"image":{{json .Config.Image}},"revision":{{json (index .Config.Labels "org.opencontainers.image.revision")}}}'
)
DOCKER_TIME = re.compile(r"(\d{4}-\d{2}-\d{2}T\d{2}:\d{2}:\d{2})(?:\.\d+)?Z")
COMMIT = re.compile(r"[0-9a-f]{12,40}")
PROGRAM_VERSION = re.compile(r"v?(\d{1,8}(?:\.\d{1,8}){0,3})(?:[-_].*)?")
STATS_WORKERS = 4
# One stats reading takes about a second. The unit is stopped after 50 s, so readings still
# missing by then are reported as unavailable rather than losing every snapshot.
STATS_DEADLINE_SECONDS = 35


def _valid_mapping(mapping: object, limit: int, value: re.Pattern = CONTAINER) -> bool:
    return isinstance(mapping, dict) and len(mapping) <= limit and all(
        isinstance(alias, str) and ALIAS.fullmatch(alias)
        and isinstance(name, str) and value.fullmatch(name)
        for alias, name in mapping.items()
    )


def refresh(
    containers: dict[str, str], output_dir: Path, *,
    volumes: dict[str, str] | None = None, applications: dict[str, str] | None = None,
    sites: dict[str, str] | None = None,
) -> None:
    if not _valid_mapping(containers, MAX_CONTAINERS):
        raise ValueError("Invalid Docker container mapping")
    volumes = {} if volumes is None else volumes
    if not _valid_mapping(volumes, docker.MAX_VOLUMES) or len(set(volumes.values())) != len(volumes):
        raise ValueError("Invalid Docker volume mapping")
    applications = {} if applications is None else applications
    if not _valid_mapping(applications, MAX_APPLICATIONS, PROJECT):
        raise ValueError("Invalid Docker application mapping")
    if sites:
        # First: the agent reads it every 15 seconds, and the readings below take a while.
        if not _valid_mapping(sites, site_containers.MAX_CONTAINERS) or len(set(sites.values())) != len(sites):
            raise ValueError("Invalid site container mapping")
        found = _site_containers(sites)
        write_snapshot(output_dir / site_containers.SNAPSHOT, {
            "status": "available" if found else "unavailable", "observedAt": _now(), "containers": found,
        })
    deadline = time.monotonic() + STATS_DEADLINE_SECONDS
    aliases = {name: alias for alias, name in volumes.items()}
    inspected = {alias: _inspect(name, aliases) for alias, name in containers.items()}
    members = {alias: _members(project) for alias, project in applications.items()}
    # Each container once, even when it is both a listed workload and an application's member.
    wanted = {container_id for metrics, container_id in inspected.values() if metrics.get("state") == "running"}
    wanted.update(
        member["id"] for found in members.values() for member in found or ()
        if member["state"] in ("running", "paused")
    )
    usage = _usage(wanted, deadline)
    for alias, (metrics, container_id) in inspected.items():
        if metrics.get("state") == "running":
            metrics["usage"] = usage.get(container_id, {"status": "unavailable"})
        _write(output_dir, alias, metrics)
    for alias, found in members.items():
        _write(output_dir, alias, {} if found is None else _application(found, usage))


def _write(output_dir: Path, alias: str, metrics: dict[str, object]) -> None:
    write_snapshot(output_dir / f"{alias}.json", {
        "status": "available" if metrics else "unavailable", "observedAt": _now(), **metrics,
    })


def _now() -> str:
    return datetime.now(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")


def _site_containers(sites: dict[str, str]) -> dict[str, dict[str, object]]:
    """Each approved container that exists; docker exits 1 after printing them when one does not."""
    result = _docker("container", "inspect", "--format", SITE_FORMAT, "--", *sites.values())
    if result is None or len(result.stdout) > MAX_INSPECT_BYTES:
        return {}
    aliases = {f"/{name}": alias for alias, name in sites.items()}
    found = {}
    for line in result.stdout.splitlines():
        try:
            data = json.loads(line)
        except (ValueError, RecursionError):
            continue
        alias = aliases.get(data.get("name")) if isinstance(data, dict) and isinstance(data.get("name"), str) else None
        if alias is None:
            continue
        reading = {
            "id": data.get("id"), "state": data.get("state"), "restartCount": data.get("restartCount"),
            "startedAt": _docker_time(data.get("startedAt")), "createdAt": _docker_time(data.get("createdAt")),
            "version": _version(data.get("image"), data.get("revision")),
            "memoryLimitBytes": data.get("memoryLimitBytes") or None, "cpuLimitCores": _cpu_limit(data),
        }
        reading = {key: value for key, value in reading.items() if value is not None}
        if site_containers.described(reading):
            found[alias] = reading
    return found


def _docker_time(value: object) -> str | None:
    match = DOCKER_TIME.fullmatch(value) if isinstance(value, str) else None
    # Docker's zero time, year 1: never started.
    return f"{match[1]}Z" if match and not value.startswith("0001-") else None


def _version(image: object, revision: object) -> str | None:
    """What runs: the commit an image of our own was built from, or the version in someone else's tag."""
    if not isinstance(image, str):
        return None
    name, _, tag = image.partition("@")[0].rpartition(":")
    if not name or "/" in tag:
        return None
    if COMMIT.fullmatch(tag):
        built = revision if isinstance(revision, str) and COMMIT.fullmatch(revision) else tag
        return built[:7]
    match = PROGRAM_VERSION.fullmatch(tag)
    return match[1] if match else None


def _docker(*args: str) -> subprocess.CompletedProcess | None:
    try:
        return subprocess.run(
            [DOCKER, "--host=unix:///run/docker.sock", *args],
            stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL,
            env={"PATH": "/usr/bin:/bin"}, timeout=PROBE_TIMEOUT_SECONDS, check=False,
        )
    except (OSError, ValueError, subprocess.TimeoutExpired):
        return None


def _inspect(name: str, volumes: dict[str, str] | None = None) -> tuple[dict[str, object], str | None]:
    template = VOLUME_FORMAT if volumes else FORMAT
    limit = MAX_INSPECT_BYTES if volumes else docker.MAX_SNAPSHOT_CHARS
    result = _docker("container", "inspect", "--format", template, "--", name)
    if result is None or result.returncode != 0 or len(result.stdout) > limit:
        return {}, None
    try:
        data = json.loads(result.stdout)
    except (ValueError, RecursionError):
        return {}, None
    if not isinstance(data, dict) or data.get("name") != f"/{name}":
        return {}, None
    policy = data.get("restartPolicy")
    metrics = docker.metrics({
        "state": data.get("state"), "health": data.get("health"),
        "restartCount": data.get("restartCount"), "restartPolicy": "no" if policy == "" else policy,
        "memoryLimitBytes": data.get("memoryLimitBytes"), "cpuLimitCores": _cpu_limit(data),
    })
    if metrics and volumes and isinstance(data.get("mounts"), list):
        metrics["volumeAttachments"] = _attachments(data["mounts"], volumes)
    container_id = data.get("id")
    return metrics, container_id if isinstance(container_id, str) else None


def _members(project: str) -> list[dict] | None:
    """The project's containers, without one-off runs and finished one-shot jobs; None if unknown."""
    listed = _docker(
        "ps", "--all", "--no-trunc", "--quiet",
        "--filter", f"label=com.docker.compose.project={project}",
        "--filter", "label=com.docker.compose.oneoff=False",
    )
    if listed is None or listed.returncode != 0 or len(listed.stdout) > MAX_INSPECT_BYTES:
        return None
    ids = listed.stdout.decode("ascii", "replace").split()
    if len(ids) > MAX_MEMBERS or not all(CONTAINER_ID.fullmatch(item) for item in ids):
        return None
    if not ids:
        return []
    result = _docker("container", "inspect", "--format", MEMBER_FORMAT, "--", *ids)
    if result is None or len(result.stdout) > MAX_INSPECT_BYTES:
        return None
    found = []
    # A container removed in between (a deploy) makes docker exit 1 after printing the others.
    for line in result.stdout.splitlines():
        try:
            member = json.loads(line)
        except (ValueError, RecursionError):
            continue
        if isinstance(member, dict) and member.get("id") in ids and member.get("state") in docker.STATES:
            found.append(member)
    if not found:
        return None
    return [member for member in found if not _finished_job(member)]


def _finished_job(member: dict) -> bool:
    return (
        member["state"] == "exited" and member.get("exitCode") == 0
        and member.get("restartPolicy") in ("", "no")
    )


def _application(members: list[dict], usage: dict[str, dict]) -> dict[str, object]:
    values: dict[str, object] = {
        "containers": len(members),
        "running": sum(member["state"] == "running" for member in members),
        "paused": sum(member["state"] == "paused" for member in members),
        "unhealthy": sum(
            member["state"] == "running" and member.get("health") == "unhealthy" for member in members
        ),
        "restartCount": sum(
            member["restartCount"] for member in members if type(member.get("restartCount")) is int
        ),
    }
    live = [member for member in members if member["state"] in ("running", "paused")]
    for key in ("memoryUsageBytes", "cpuUsageCores"):
        readings = [usage.get(member["id"], {}).get(key) for member in live]
        # A sum with a container missing would read as less than it is.
        if all(reading is not None for reading in readings):
            values[key] = sum(readings)
    return values


def _usage(container_ids: set, deadline: float) -> dict[str, dict]:
    ids = sorted(item for item in container_ids if item)
    if not ids:
        return {}
    pool = ThreadPoolExecutor(max_workers=STATS_WORKERS)
    futures = {pool.submit(read_usage, container_id): container_id for container_id in ids}
    done, _ = wait(futures, timeout=max(0, deadline - time.monotonic()))
    pool.shutdown(wait=False, cancel_futures=True)
    return {futures[future]: future.result() for future in done}


def _attachments(mounts: list, volumes: dict[str, str]) -> dict[str, str]:
    modes: dict[str, str] = {}
    for mount in mounts:
        if not isinstance(mount, dict) or not isinstance(mount.get("name"), str):
            continue
        alias, writable = volumes.get(mount["name"]), mount.get("rw")
        if alias is not None and type(writable) is bool:
            mode = "rw" if writable else "ro"
            modes[alias] = mode if modes.get(alias, mode) == mode else "mixed"
    return modes


def _cpu_limit(data: dict) -> float | None:
    nano = data.get("nanoCpus")
    if type(nano) is int and 0 < nano <= docker.MAX_INTEGER:
        return nano / 1_000_000_000
    quota, period = data.get("cpuQuota"), data.get("cpuPeriod")
    if (
        type(quota) is int and type(period) is int
        and 0 < quota <= docker.MAX_INTEGER and 0 <= period <= docker.MAX_INTEGER
    ):
        return quota / (period or 100_000)
    return None


def main() -> int:
    parser = argparse.ArgumentParser(description="Update local Docker workload snapshots")
    parser.add_argument("containers", type=Path, help="Protected JSON Docker allowlists")
    parser.add_argument("output_dir", type=Path, help="Snapshot directory")
    args = parser.parse_args()
    try:
        settings = json.loads(args.containers.read_bytes())
        if isinstance(settings, dict) and isinstance(settings.get("containers"), dict):
            if not isinstance(settings.get("volumes"), dict):
                raise ValueError("Invalid Docker volume mapping")
            optional = {key: settings[key] for key in ("applications", "sites") if key in settings}
            refresh(settings["containers"], args.output_dir, volumes=settings["volumes"], **optional)
        else:
            refresh(settings, args.output_dir)
    except (OSError, ValueError, RecursionError):
        parser.exit(1, "Docker snapshots could not be updated\n")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
