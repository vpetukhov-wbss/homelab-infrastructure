"""Send a synthetic sample using the agent's production encoder and HTTP transport."""

from dataclasses import replace
from datetime import datetime, timezone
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
    from pulse_agent.collectors import docker, releases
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
    values["dockerApplications"] = docker.collect_applications({"a-private-shop": str(root / "a-shop.json")})
    values["releases"] = releases.collect({"r-private-pulse": str(root)})
sample = Sample.host(values)
if len(sys.argv) > 2:
    sample = replace(sample, observed_at=datetime.fromisoformat(sys.argv[2]))
payload = sample.encode()
transport = Transport(sys.argv[1], os.environ["PULSE_TEST_BEARER"], timeout=5)
if transport.send(payload) is not Outcome.ACK:
    raise SystemExit("The receiver did not acknowledge the agent sample.")
sys.stdout.buffer.write(payload)
