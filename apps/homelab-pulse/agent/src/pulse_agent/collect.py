import json
import logging

from .collectors import host
from .config import Config
from .models import MAX_SAMPLE_BYTES, Sample
from .outbox import Outbox
from .transport import Outcome, Transport

LOG = logging.getLogger(__name__)
# Sections a receiver older than this agent may not know (a rolled-back receiver, or agents updated
# first), the newest first. It rejects the whole sample for them, so the rest is sent again: without
# the newest, and only if that is rejected too without the older ones.
NEWER_SECTIONS = (
    ("security",), ("visits",), ("sites", "siteContainers"), ("dockerApplications", "releases", "pipelines"),
)


def tick(config: Config, transport: Transport) -> int:
    outbox = Outbox(config.state_directory)
    with outbox.sender() as acquired:
        if not acquired:
            return 0

        collection_failed = False
        try:
            outbox.enqueue(Sample.host(host.collect(config, use_cache=True)))
        except (OSError, ValueError, IndexError):
            LOG.error("Host collection failed")
            collection_failed = True

        removed = outbox.prune(config.max_pending, config.max_age_seconds)
        if removed:
            LOG.warning("Expired or excess samples removed: %s", removed)

        pending = outbox.pending()
        delivery = pending[-1:] + pending[:-1][:config.send_limit - 1]
        for path in delivery:
            with path.open("rb") as stream:
                payload = stream.read(MAX_SAMPLE_BYTES + 1)
            if len(payload) > MAX_SAMPLE_BYTES:
                LOG.warning("Removing an oversized queued sample")
                path.unlink()
                continue
            result = transport.send(payload)
            for sections in NEWER_SECTIONS:
                if result is Outcome.REJECTED and (reduced := _without(payload, sections)) is not None:
                    LOG.warning("Receiver rejected a sample; sending it without %s", ", ".join(sections))
                    payload = reduced
                    result = transport.send(payload)
            if result is Outcome.RETRY:
                LOG.warning("Delivery did not complete. Samples remain queued")
                return 1
            if result is Outcome.REJECTED:
                LOG.warning("Receiver rejected sample %s", path.stem[21:])
            path.unlink()
        return int(collection_failed)


def _without(payload: bytes, sections: tuple[str, ...]) -> bytes | None:
    try:
        sample = json.loads(payload)
        removed = [name for name in sections if sample["values"].pop(name, None) is not None]
    except (ValueError, KeyError, TypeError, AttributeError, RecursionError):
        return None
    return json.dumps(sample, separators=(",", ":")).encode("utf-8") if removed else None
