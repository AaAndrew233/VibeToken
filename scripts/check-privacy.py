"""Check tracked files or a built app without printing matched values."""

import argparse
import re
import subprocess
import sys
from pathlib import Path

CREDENTIAL = re.compile(
    rb"-----BEGIN (?:[A-Z0-9]+ )*PRIVATE KEY-----"
    rb"|(?:sk-|gh[pousr]_|github_pat_|glpat-|xox[baprs]-)[\w-]{20,}"
    rb"|(?:AKIA|ASIA)[A-Z0-9]{16}|AIza[\w-]{35}"
    rb"|eyJ[\w-]{10,}\.[\w-]{10,}\.[\w-]{12,}"
)
LOCAL_FILE = re.compile(
    r"\.env(?:\..+)?|.+\.(?:pem|key|p12|pfx|log|(?:db|vscdb|sqlite3?)(?:-.+)?)"
    r"|sub2api-(?:session|connection|capacity-config)\.json|cursor-usage\.csv",
    re.I,
)
BUILD_PATH = re.compile(rb"/(?:Users|home)/[^/\0\n]+/|/var/folders/|/private/tmp/|/\.build/")
CHUNK = 1024 * 1024


def finding(path, bundle):
    if LOCAL_FILE.fullmatch(path.name) and path.name != ".env.example":
        return "local data file"
    if path.is_symlink():
        return "unexpected symlink"
    with path.open("rb") as source:
        tail = b""
        while chunk := source.read(CHUNK):
            data = tail + chunk
            if CREDENTIAL.search(data):
                return "possible credential"
            if bundle and BUILD_PATH.search(data):
                return "local build path"
            tail = data[-512:]
    return None


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path)
    args = parser.parse_args()
    if args.app:
        if not (args.app / "Contents/MacOS/VibeToken").is_file():
            parser.error("Expected a built VibeToken app")
        files = (p for p in args.app.rglob("*") if p.is_symlink() or p.is_file())
    else:
        tracked = subprocess.check_output(["git", "ls-files", "-z"], timeout=15)
        files = (Path(p.decode()) for p in tracked.split(b"\0") if p)
    failed = False
    for path in files:
        reason = finding(path, args.app is not None)
        if reason:
            failed = True
            print(f"Privacy check failed ({reason}) in {path.name!r}", file=sys.stderr)
    return int(failed)


if __name__ == "__main__":
    sys.exit(main())
