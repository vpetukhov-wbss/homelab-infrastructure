#!/usr/bin/python3
"""Print the SHA-256 of a file as the device holds it, not as the page cache does.

A copy that was only cached would pass a plain read even if it never reached the stick, so
the file is flushed, its cached pages are dropped, and only then is it read. (dd's direct
mode would do, but the Rust dd on node4 refuses a file whose size is not a multiple of the
sector.) Managed by Ansible (homelab), role usb_backup.
"""
import hashlib
import os
import sys


def main() -> int:
    if len(sys.argv) != 2:
        print("usage: usb-backup-sum FILE", file=sys.stderr)
        return 2
    fd = os.open(sys.argv[1], os.O_RDONLY)
    try:
        os.fsync(fd)
        os.posix_fadvise(fd, 0, 0, os.POSIX_FADV_DONTNEED)
        digest = hashlib.sha256()
        while chunk := os.read(fd, 1 << 20):
            digest.update(chunk)
    finally:
        os.close(fd)
    print(digest.hexdigest())
    return 0


if __name__ == "__main__":
    sys.exit(main())
