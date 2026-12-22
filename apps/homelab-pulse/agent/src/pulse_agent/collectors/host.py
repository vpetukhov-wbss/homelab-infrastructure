import logging
import os
from pathlib import Path

from ..config import Config
from . import (
    docker, gitea, gitea_actions, nginx, nginx_access, pipelines, postgresql, rabbitmq, redis_info, releases,
    security, site_containers, sites, smart, sqlite_storage, tls_endpoint, visits,
)

LOG = logging.getLogger(__name__)
CPU_NAMES = ("user", "nice", "system", "idle", "iowait", "irq", "softirq", "steal")
MEMORY_NAMES = {
    "MemTotal": "totalBytes",
    "MemAvailable": "availableBytes",
    "SwapTotal": "swapTotalBytes",
    "SwapFree": "swapFreeBytes",
}


def read_memory(proc: Path) -> dict[str, int]:
    memory = {}
    for row in (proc / "meminfo").read_text(encoding="utf-8").splitlines():
        key, _, value = row.partition(":")
        if key in MEMORY_NAMES:
            memory[MEMORY_NAMES[key]] = int(value.split()[0]) * 1024
    return memory


def collect(
    config: Config, proc: Path = Path("/proc"), network_root: Path = Path("/sys/class/net"),
    *, use_cache: bool = False,
) -> dict[str, object]:
    cpu = (proc / "stat").read_text(encoding="utf-8").splitlines()[0].split()
    if cpu[0] != "cpu" or len(cpu) < len(CPU_NAMES) + 1:
        raise ValueError("Invalid aggregate CPU counters")
    ticks = os.sysconf("SC_CLK_TCK")
    cpu_times = {name: int(value) / ticks for name, value in zip(CPU_NAMES, cpu[1:])}

    memory = read_memory(proc)
    if len(memory) != len(MEMORY_NAMES):
        raise ValueError("Missing Linux memory counters")

    loads = (proc / "loadavg").read_text(encoding="utf-8").split()[:3]
    if len(loads) != 3:
        raise ValueError("Missing Linux load averages")
    values: dict[str, object] = {
        "bootId": (proc / "sys/kernel/random/boot_id").read_text(encoding="utf-8").strip(),
        "cpuTimesSeconds": cpu_times,
        "memory": memory,
        "loadAverage": [float(value) for value in loads],
        "uptimeSeconds": float((proc / "uptime").read_text(encoding="utf-8").split()[0]),
        "filesystems": _filesystems(config.filesystems),
        "network": _network(config.network, network_root),
        "temperaturesCelsius": _temperatures(config.temperatures),
    }
    if config.fans:
        values["fanSpeedsRpm"] = _fan_speeds(config.fans)
    if config.smart_snapshots:
        values["diskSmart"] = smart.collect(config.smart_snapshots)
    if config.docker_snapshots:
        values["dockerWorkloads"] = docker.collect(config.docker_snapshots)
    if config.docker_volume_snapshots:
        values["dockerVolumes"] = docker.collect_volumes(config.docker_volume_snapshots)
    if config.docker_application_snapshots:
        values["dockerApplications"] = docker.collect_applications(config.docker_application_snapshots)
    if config.releases:
        values["releases"] = releases.collect(config.releases)
    if config.pipeline_snapshots:
        values["pipelines"] = pipelines.collect(config.pipeline_snapshots)
    if config.sites_snapshot:
        values["sites"] = sites.collect(config.sites_snapshot)
    if config.site_containers_snapshot:
        values["siteContainers"] = site_containers.collect(
            config.site_containers_snapshot, config.state_directory if use_cache else None)
    if config.visits_snapshot:
        values["visits"] = visits.collect(config.visits_snapshot)
    if config.security_snapshot:
        values["security"] = security.collect(config.security_snapshot)
    if config.tls:
        values["tls"] = tls_endpoint.collect(config.tls, config.state_directory if use_cache else None)
    if config.nginx_status_url:
        values["nginx"] = nginx.collect(config.nginx_status_url)
    if config.nginx_access_log:
        cache_dir = config.state_directory if use_cache else None
        values["nginxAccess"] = nginx_access.collect(config.nginx_access_log, cache_dir)
    if config.sqlite_databases:
        values["sqliteStorage"] = sqlite_storage.collect(config.sqlite_databases)
    if config.redis:
        values["redis"] = redis_info.collect(config.redis, config.state_directory if use_cache else None)
    if config.postgresql:
        values["postgresql"] = postgresql.collect(config.postgresql, config.state_directory if use_cache else None)
    if config.rabbitmq:
        values["rabbitmq"] = rabbitmq.collect(config.rabbitmq, config.state_directory if use_cache else None)
    if config.gitea_health_url:
        cache_dir = config.state_directory if use_cache else None
        values["gitea"] = gitea.collect(config.gitea_health_url, cache_dir)
    if config.gitea_actions_snapshot:
        values["giteaActions"] = gitea_actions.collect(config.gitea_actions_snapshot)
    return values


def _filesystems(paths: dict[str, str]) -> dict[str, dict[str, int]]:
    filesystems = {}
    for alias, path in paths.items():
        try:
            info = os.statvfs(path)
        except OSError:
            LOG.warning("Filesystem sample unavailable for %s", alias)
            continue
        filesystems[alias] = {
            "totalBytes": info.f_blocks * info.f_frsize,
            "availableBytes": info.f_bavail * info.f_frsize,
        }
    return filesystems


def _network(interfaces: dict[str, str], root: Path) -> dict[str, dict[str, int]]:
    counters = {}
    for alias, name in interfaces.items():
        stats = root / name / "statistics"
        try:
            counters[alias] = {
                "rxBytes": int((stats / "rx_bytes").read_text(encoding="utf-8")),
                "txBytes": int((stats / "tx_bytes").read_text(encoding="utf-8")),
            }
        except (OSError, ValueError):
            LOG.warning("Network sample unavailable for %s", alias)
    return counters


def _temperatures(paths: dict[str, str]) -> dict[str, float]:
    values = {}
    for alias, path in paths.items():
        try:
            values[alias] = int(Path(path).read_text(encoding="utf-8")) / 1000
        except (OSError, ValueError):
            LOG.warning("Temperature sample unavailable for %s", alias)
    return values


def _fan_speeds(paths: dict[str, str]) -> dict[str, int]:
    values = {}
    for alias, path in paths.items():
        try:
            rpm = int(Path(path).read_text(encoding="utf-8"))
            if rpm < 0:
                raise ValueError("Negative fan speed")
            values[alias] = rpm
        except (OSError, ValueError):
            LOG.warning("Fan speed sample unavailable for %s", alias)
    return values
