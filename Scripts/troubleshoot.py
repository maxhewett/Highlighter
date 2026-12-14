#!/usr/bin/env python3
"""Read a Highlighter support report through the Mac's loopback listener."""

import argparse
import http.client
import json
from pathlib import Path
import shlex
import subprocess
import sys
from uuid import UUID


def load_report(args, path):
    url = f"http://127.0.0.1:{args.port}/api/v1/{path}"
    if args.ssh:
        ssh = ["ssh", "-o", "BatchMode=yes", "-o", "ConnectTimeout=8"]
        if args.identity:
            ssh.extend(["-i", str(Path(args.identity).expanduser())])
        command = shlex.join(["/usr/bin/curl", "-fsS", "--noproxy", "127.0.0.1", "--max-time", "30", url])
        output = subprocess.run([*ssh, "--", args.ssh, command], capture_output=True, check=True, timeout=40)
        return json.loads(output.stdout)
    connection = http.client.HTTPConnection("127.0.0.1", args.port, timeout=30)
    try:
        connection.request("GET", f"/api/v1/{path}")
        with connection.getresponse() as response:
            if response.status != 200:
                raise OSError(f"The local Highlighter server returned HTTP {response.status}.")
            return json.load(response)
    finally:
        connection.close()


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--port", default=8797, type=int, help="Mac's loopback server port")
    parser.add_argument("--ssh", metavar="USER@MAC", help="Use an existing SSH connection to the parent or standalone Mac")
    parser.add_argument("--identity", metavar="PATH", help="Existing SSH identity file")
    parser.add_argument("--child", type=UUID, help="Child instance ID from the overview report")
    parser.add_argument("--recording", type=UUID, help="Read a single recording's job and logs")
    args = parser.parse_args()
    if not 1024 <= args.port <= 65535:
        parser.error("choose a loopback port from 1024 to 65535")
    if args.identity and not args.ssh:
        parser.error("--identity requires --ssh")
    if bool(args.child) != bool(args.recording):
        parser.error("--child and --recording are used together")
    path = f"instances/{args.child}/recordings/{args.recording}" if args.recording else "troubleshooting"
    try:
        report = load_report(args, path)
    except subprocess.CalledProcessError as error:
        parser.exit(1, f"Could not read Highlighter through SSH. {error.stderr.decode(errors='replace').strip()}\n")
    except (OSError, ValueError, subprocess.TimeoutExpired) as error:
        parser.exit(1, f"Could not read the Highlighter report. {error}\n")
    json.dump(report, sys.stdout, indent=2, ensure_ascii=False)
    print()


if __name__ == "__main__":
    main()
