#!/usr/bin/env python3
"""Start llama.cpp workers and run distributed inference on macOS or Windows."""

import argparse
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys


RPC_PORT = 50052


def port_number(value):
    if not value.isascii() or not value.isdecimal() or len(value) > 5:
        raise argparse.ArgumentTypeError("Port must be a number from 1 to 65535.")
    port = int(value)
    if not 1 <= port <= 65535:
        raise argparse.ArgumentTypeError("Port must be a number from 1 to 65535.")
    return port


def endpoint(value):
    host, separator, port = value.partition(":")
    if not re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9.-]*", host):
        raise argparse.ArgumentTypeError("Use a worker hostname or IPv4 address, optionally with :port.")
    return f"{host}:{port_number(port) if separator else RPC_PORT}"


def main(argv):
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--bin-dir", type=Path, help="Directory containing the llama.cpp binaries. Defaults to PATH.")
    commands = parser.add_subparsers(dest="command", required=True)
    worker = commands.add_parser("worker", help="Start an RPC server on this machine.")
    worker.add_argument("--bind", required=True, help="Local address on your private LAN.")
    worker.add_argument("--port", type=port_number, default=RPC_PORT)
    run = commands.add_parser("run", help="Run llama-cli with one or more remote workers.")
    run.add_argument("workers", nargs="+", type=endpoint, metavar="HOST[:PORT]")
    split = argv.index("--") if "--" in argv else len(argv)
    args = parser.parse_args(argv[:split])
    extra = argv[split + 1:]

    if args.command == "worker":
        binary = "ggml-rpc-server"
        options = ["-H", args.bind, "-p", str(args.port)]
    else:
        if not extra:
            run.error("Pass llama-cli options after --, for example -- -m model.gguf -p Hello.")
        if len({item.lower() for item in args.workers}) != len(args.workers):
            run.error("List each worker endpoint only once.")
        binary = "llama-cli"
        options = ["--rpc", ",".join(args.workers), "--split-mode", "layer"]

    name = binary + (".exe" if os.name == "nt" else "")
    if args.bin_dir is not None:
        executable = args.bin_dir.expanduser().resolve() / name
        if not executable.is_file():
            parser.error(f"{name} was not found in {args.bin_dir}.")
    else:
        executable = shutil.which(name)
        if executable is None:
            parser.error(f"{name} was not found on PATH. Supply --bin-dir.")

    try:
        return subprocess.call([str(executable), *options, *extra])
    except KeyboardInterrupt:
        return 130
    except OSError as error:
        parser.error(f"Could not start {name}: {error}")


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
