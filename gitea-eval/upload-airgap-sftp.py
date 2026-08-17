#!/usr/bin/env python3
"""Resume-capable recursive SFTP uploader for the air-gap bundle."""

from __future__ import annotations

import argparse
import os
import posixpath
import stat
import time
from pathlib import Path, PurePosixPath

import paramiko


def ensure_remote_directory(sftp: paramiko.SFTPClient, path: str) -> None:
    current = "/" if path.startswith("/") else ""
    for part in path.strip("/").split("/"):
        current = posixpath.join(current, part)
        try:
            mode = sftp.stat(current).st_mode
            if not stat.S_ISDIR(mode):
                raise RuntimeError(f"Remote path is not a directory: {current}")
        except FileNotFoundError:
            sftp.mkdir(current)


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument("source", type=Path)
    parser.add_argument("destination")
    parser.add_argument("--host", required=True)
    parser.add_argument("--user", required=True)
    parser.add_argument("--port", type=int, default=22)
    parser.add_argument("--file-list", type=Path)
    parser.add_argument("--force", action="store_true")
    args = parser.parse_args()

    source = args.source.resolve()
    if args.file_list:
        files = []
        for relative_text in args.file_list.read_text(encoding="utf-8").splitlines():
            relative = Path(*PurePosixPath(relative_text).parts)
            candidate = (source / relative).resolve()
            if source not in candidate.parents or not candidate.is_file():
                raise RuntimeError(f"Unsafe or missing file-list entry: {relative_text}")
            files.append(candidate)
        files = sorted(set(files))
    else:
        files = sorted(path for path in source.rglob("*") if path.is_file())
    total = sum(path.stat().st_size for path in files)
    transferred = 0
    started = time.monotonic()

    client = paramiko.SSHClient()
    client.load_system_host_keys()
    client.set_missing_host_key_policy(paramiko.RejectPolicy())
    client.connect(
        args.host,
        port=args.port,
        username=args.user,
        look_for_keys=True,
        allow_agent=True,
        timeout=15,
    )

    try:
        sftp = client.open_sftp()
        ensure_remote_directory(sftp, args.destination)

        for index, local_path in enumerate(files, 1):
            relative = local_path.relative_to(source).as_posix()
            remote_path = posixpath.join(args.destination, relative)
            ensure_remote_directory(sftp, posixpath.dirname(remote_path))
            local_size = local_path.stat().st_size
            remote_size = -1
            try:
                remote_size = sftp.stat(remote_path).st_size
            except FileNotFoundError:
                pass

            if remote_size == local_size and not args.force:
                transferred += local_size
                continue

            if not args.force and 0 <= remote_size < local_size:
                with local_path.open("rb") as local_handle:
                    local_handle.seek(remote_size)
                    with sftp.open(remote_path, "ab") as remote_handle:
                        while chunk := local_handle.read(4 * 1024 * 1024):
                            remote_handle.write(chunk)
                transferred += local_size
            else:
                sftp.put(str(local_path), remote_path)
                transferred += local_size

            if index % 100 == 0 or local_size >= 256 * 1024 * 1024:
                elapsed = max(time.monotonic() - started, 0.001)
                print(
                    f"{index}/{len(files)} files, "
                    f"{transferred / 1024**3:.2f}/{total / 1024**3:.2f} GiB, "
                    f"{transferred / elapsed / 1024**2:.1f} MiB/s",
                    flush=True,
                )

            timestamp = int(local_path.stat().st_mtime)
            sftp.utime(remote_path, (timestamp, timestamp))

        print(f"Upload complete: {len(files)} files, {total} bytes", flush=True)
    finally:
        client.close()

    return 0


if __name__ == "__main__":
    raise SystemExit(main())
