#!/usr/bin/env python3
"""Build one native scheme at a time with a small Xcode job limit."""
import argparse, fcntl, pathlib, platform, subprocess, sys
root = pathlib.Path(__file__).resolve().parents[1]
p = argparse.ArgumentParser(description=__doc__)
p.add_argument('scheme', choices=['Server', 'MediaAnalyzer', 'Highlighter'], nargs='?', default='Server')
p.add_argument('action', choices=['build', 'test'], nargs='?', default='build')
p.add_argument('--release', action='store_true')
p.add_argument('--sign', action='store_true', help='Use the Highlighter app target’s automatic signing configuration.')
args = p.parse_args()
if args.sign and (args.scheme != 'Highlighter' or args.action != 'build'):
    p.error('--sign requires Highlighter build')
(root / '.build').mkdir(exist_ok=True)
with (root / '.build/xcode-build.lock').open('w') as lock:
    try: fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
    except BlockingIOError: sys.exit('Another Highlighter build is running. Wait for it to finish.')
    destination = f'platform=macOS,arch={platform.machine()}'
    command = ['xcodebuild', '-project', 'Highlighter.xcodeproj', '-scheme', args.scheme,
               '-configuration', 'Release' if args.release else 'Debug', '-destination', destination,
               '-derivedDataPath', '.build/xcode', '-clonedSourcePackagesDirPath', '.build/xcode-packages',
               '-jobs', '2', args.action]
    command += ['-allowProvisioningUpdates'] if args.sign else ['CODE_SIGNING_ALLOWED=NO']
    sys.exit(subprocess.run(command, cwd=root).returncode)
