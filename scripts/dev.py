#!/usr/bin/env python3
"""Rebuild Ichor's Blood view when src/view.blood is saved."""
from __future__ import annotations

import fcntl
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import time


PROJECT = Path(__file__).resolve().parent.parent
BUILD = PROJECT / "build" / "live"
VIEW = PROJECT / "src" / "view.blood"
ABI_TYPE = "ichor.DrawFrame"


def state_abi(binary: Path) -> tuple[str, str]:
    with binary.with_name(binary.name + ".state-abi.json").open() as source:
        report = json.load(source)
    return report["schema"], report["hash"]


def build_view(compiler: str, image: Path, host_abi: tuple[str, str]) -> bool:
    result = subprocess.run(
        [compiler, "build", "--frozen", "--dev", "--emit", "dylib",
         "--state-type", ABI_TYPE, "ichor.render_frame", "-o", str(image)],
        cwd=PROJECT, check=False,
    )
    if result.returncode:
        print("Ichor Live: view build failed.", flush=True)
        return False
    if state_abi(image) != host_abi:
        print("Ichor Live: the state layout changed. Restart the live app after this edit.", flush=True)
        return False
    return True


def publish(directory: Path, generation: int) -> None:
    pending = directory / "next"
    pending.write_text(f"{generation}\n", encoding="ascii")
    pending.replace(directory / "current")


def read_view() -> bytes | None:
    try:
        return VIEW.read_bytes()
    except FileNotFoundError:
        # Some editors briefly replace the file during an atomic save.
        return None


def watch(compiler: str, directory: Path, host_abi: tuple[str, str]) -> int:
    generation = 1
    previous = read_view()
    if not build_view(compiler, directory / f"view-{generation}.dylib", host_abi):
        return 1
    publish(directory, generation)

    env = os.environ.copy()
    env["ICHOR_LIVE_DIR"] = str(directory)
    env.setdefault("ICHOR_DATA_DIR", str(PROJECT / "build" / "live-data"))
    app = subprocess.Popen(
        [str(BUILD / "Ichor.app" / "Contents" / "MacOS" / "Ichor")],
        cwd=PROJECT, env=env, start_new_session=True,
    )
    print("Ichor Live: save src/view.blood to reload. Press Ctrl-C to stop.", flush=True)
    try:
        while app.poll() is None:
            time.sleep(0.25)
            source = read_view()
            if source is None or source == previous:
                continue
            previous = source
            generation += 1
            if build_view(compiler, directory / f"view-{generation}.dylib", host_abi):
                if app.poll() is None and read_view() == source:
                    publish(directory, generation)
        return app.returncode
    finally:
        if app.poll() is None:
            app.terminate()
            app.wait()


def main() -> int:
    compiler = os.environ.get("BLOOD") or "blood"
    BUILD.mkdir(parents=True, exist_ok=True)
    with (BUILD / "session.lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            print("Ichor Live: a live session is already running.", file=sys.stderr)
            return 1
        subprocess.run([str(PROJECT / "scripts" / "build-app.sh"), "--live"], cwd=PROJECT, check=True)
        host_abi = state_abi(BUILD / "Ichor")
        with tempfile.TemporaryDirectory(prefix="session-", dir=BUILD) as temp:
            return watch(compiler, Path(temp), host_abi)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except KeyboardInterrupt:
        sys.exit(0)
    except subprocess.CalledProcessError as error:
        sys.exit(error.returncode)
    except (OSError, KeyError, ValueError) as error:
        print(f"Ichor Live: {error}", file=sys.stderr)
        sys.exit(1)
