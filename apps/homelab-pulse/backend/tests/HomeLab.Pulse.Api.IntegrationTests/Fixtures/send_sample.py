"""Send a synthetic sample using the agent's production encoder and HTTP transport."""

from dataclasses import replace
from datetime import datetime, timedelta, timezone
import os
from pathlib import Path
import sys

from pulse_agent.models import Sample
from pulse_agent.transport import Outcome, Transport

values = {
    "bootId": "8efee3f4-a0e6-4517-a139-8abe1252ed19",
    "cpuTimesSeconds": dict.fromkeys(("user", "nice", "system", "idle", "iowait", "irq", "softirq", "steal"), 1),
    "memory": {"totalBytes": 4096, "availableBytes": 2048, "swapTotalBytes": 0, "swapFreeBytes": 0},
    "loadAverage": [0.25, 0.5, 0.75],
    "uptimeSeconds": 42,
    "filesystems": {},
    "network": {},
    "temperaturesCelsius": {},
}
if directory := os.environ.get("PULSE_TEST_FILES"):
    from pulse_agent.collectors import docker, pipelines, releases, site_containers, sites
    from pulse_agent.snapshots import write_snapshot

    root = Path(directory)
    root.mkdir()
    now = datetime.now(timezone.utc).isoformat(timespec="seconds").replace("+00:00", "Z")
    write_snapshot(root / "a-shop.json", {
        "status": "available", "observedAt": now, "containers": 2, "running": 2, "paused": 0,
        "unhealthy": 0, "restartCount": 1, "memoryUsageBytes": 4096, "cpuUsageCores": 0.25,
    })
    (root / "released").write_text(f"2026-01-06T10:00:00Z {'b' * 40}\n")
    (root / "checked").write_text(f"{now}\n")
    (root / "status").write_text(f"{now} current {'b' * 40}\n")
    (root / "history").write_text(
        f"2026-01-05T10:00:00Z refused {'c' * 40} unsigned\n2026-01-06T10:00:00Z deployed {'b' * 40}\n"
    )
    # A day ago: two deploys, one of which failed.
    earlier = (datetime.now(timezone.utc) - timedelta(days=1)).strftime("%Y-%m-%dT%H:%M:%SZ")
    (root / "runs").write_text(f"{earlier} {'b' * 40} 80 deployed\n{earlier} {'c' * 40} 20 failed\n")
    write_snapshot(root / "p-pulse.json", {
        "status": "available", "observedAt": now, "windowDays": 7, "runs": 5, "succeeded": 4, "failed": 1,
        "cancelled": 0, "medianSeconds": 95, "slowestSeconds": 130,
        "recent": [{"workflows": ["ci"], "commit": "ddddddd", "result": "success", "startedAt": now, "seconds": 95}],
        "active": [{
            "workflows": ["ci"], "commit": "eeeeeee", "state": "running", "startedAt": now,
            "jobs": [{"name": "build", "state": "running", "startedAt": now, "step": "Run tests", "stepsDone": 2, "stepsTotal": 5}],
        }],
    })
    values["dockerApplications"] = docker.collect_applications({"a-private-shop": str(root / "a-shop.json")})
    values["releases"] = releases.collect({"r-private-pulse": str(root)})
    values["pipelines"] = pipelines.collect({"p-private-pulse": str(root / "p-pulse.json")})
    edge = {"result": "ok", "connectMs": 0.5, "tlsMs": 8.0, "waitMs": 3.25, "downloadMs": 0.25, "lookupMs": 1.5}
    write_snapshot(root / "sites.json", {
        "status": "available", "observedAt": now, "sites": {"shop": {
            "checks": [{"at": now, "edge": edge, "direct": {"result": "ok", "totalMs": 3.5}}],
            "certificateExpiresAt": "2099-01-01T00:00:00Z",
        }},
    })
    write_snapshot(root / "site-containers.json", {
        "status": "available", "observedAt": now, "containers": {"k-shop-web": {
            "id": "a" * 64, "state": "exited", "restartCount": 1, "startedAt": now, "createdAt": now, "version": "abcdef1",
        }},
    })
    values["sites"] = sites.collect(str(root / "sites.json"))
    values["siteContainers"] = site_containers.collect(str(root / "site-containers.json"), None)
sample = Sample.host(values)
if len(sys.argv) > 2:
    sample = replace(sample, observed_at=datetime.fromisoformat(sys.argv[2]))
payload = sample.encode()
transport = Transport(sys.argv[1], os.environ["PULSE_TEST_BEARER"], timeout=5)
if transport.send(payload) is not Outcome.ACK:
    raise SystemExit("The receiver did not acknowledge the agent sample.")
sys.stdout.buffer.write(payload)
