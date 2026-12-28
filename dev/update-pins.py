#!/usr/bin/env python3
"""Move the source pins in pkgs/sources.nix to newer upstream commits.

Each pin to follow has a comment above it:

    # update: branch <name>     the head of that branch
    # update: tag <regex>       the highest-versioned tag matching the regex

A pin only moves to a commit newer than the one it has. Pins without the
comment are left alone. Prints one Markdown line per moved pin.

Usage: dev/update-pins.py [--dry-run]   (from anywhere; needs git and nix)
"""

import json
import re
import subprocess
import sys
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
SOURCES = ROOT / "pkgs" / "sources.nix"

# The two ways sources.nix writes a pin, each after its "update:" comment.
PIN = re.compile(
    r"# update: (?P<kind>branch|tag) (?P<ref>\S+)\n"
    r"(?:\s*#[^\n]*\n)*"
    r"[^\"]*?(?:"
    r'gh\s+"(?P<owner1>[^"]+)"\s+"(?P<repo1>[^"]+)"\s+"(?P<rev1>[0-9a-f]{40})"\s+"(?P<hash1>sha256-[^"]+)"'
    r"|"
    r'fetchFromGitHub \{\s*owner = "(?P<owner2>[^"]+)";\s*repo = "(?P<repo2>[^"]+)";\s*'
    r'rev = "(?P<rev2>[0-9a-f]{40})";\s*hash = "(?P<hash2>sha256-[^"]+)";'
    r"(?P<subs>\s*fetchSubmodules = true;)?"
    r")"
)


def run(*cmd, cwd=None):
    return subprocess.run(
        cmd, cwd=cwd, check=True, text=True, stdout=subprocess.PIPE
    ).stdout.strip()


def version(tag):
    return [int(n) for n in re.findall(r"\d+", tag)]


def target(url, kind, ref):
    """The commit to move to, and the name to report it by."""
    if kind == "branch":
        out = run("git", "ls-remote", url, f"refs/heads/{ref}")
        if not out:
            sys.exit(f"{url}: no branch {ref}")
        return out.split()[0], ref
    tags = {}
    for line in run("git", "ls-remote", "--tags", url).splitlines():
        sha, name = line.split()
        name = name.removeprefix("refs/tags/")
        # "<tag>^{}" is the commit an annotated tag points at.
        peeled = name.endswith("^{}")
        name = name.removesuffix("^{}")
        if re.fullmatch(ref, name) and (peeled or name not in tags):
            tags[name] = sha
    if not tags:
        sys.exit(f"{url}: no tag matches {ref}")
    name = max(tags, key=version)
    return tags[name], name


def commit_times(url, *revs):
    with tempfile.TemporaryDirectory() as d:
        run("git", "init", "-q", d)
        run("git", "fetch", "-q", "--depth=1", "--filter=tree:0", url, *revs, cwd=d)
        return [int(run("git", "show", "-s", "--format=%ct", r, cwd=d)) for r in revs]


def prefetch(owner, repo, rev, submodules):
    """The hash fetchFromGitHub expects for this commit."""
    if submodules:
        out = run(
            "nix", "run", "--inputs-from", str(ROOT), "nixpkgs#nix-prefetch-git", "--",
            "--url", f"https://github.com/{owner}/{repo}.git",
            "--rev", rev, "--fetch-submodules", "--quiet",
        )
    else:
        out = run("nix", "flake", "prefetch", "--json", f"github:{owner}/{repo}/{rev}")
    return json.loads(out)["hash"]


def main():
    dry_run = "--dry-run" in sys.argv[1:]
    text = SOURCES.read_text()
    pins = list(PIN.finditer(text))
    if len(pins) != text.count("# update: "):
        sys.exit("an '# update:' comment is not followed by a pin this script can read")

    for pin in pins:
        owner = pin["owner1"] or pin["owner2"]
        repo = pin["repo1"] or pin["repo2"]
        rev = pin["rev1"] or pin["rev2"]
        old_hash = pin["hash1"] or pin["hash2"]
        url = f"https://github.com/{owner}/{repo}.git"

        new, name = target(url, pin["kind"], pin["ref"])
        if new == rev:
            continue
        old_time, new_time = commit_times(url, rev, new)
        if new_time <= old_time:
            continue

        print(
            f"- `{owner}/{repo}` to {name}: "
            f"[`{rev[:10]}...{new[:10]}`](https://github.com/{owner}/{repo}/compare/{rev}...{new})",
            flush=True,
        )
        if dry_run:
            continue

        # A rev is unique in the file, so replacing by value hits only this pin.
        new_hash = prefetch(owner, repo, new, bool(pin["subs"]))
        text = text.replace(rev, new).replace(old_hash, new_hash)
        if pin["ref"] == "rpi5-edk2-master":
            text = re.sub(r"buildEpoch = \d+;", f"buildEpoch = {new_time};", text)
        if pin["ref"].startswith(r"1\."):
            text = re.sub(
                r'(raspberrypi-firmware = \{\s*version = )"[^"]*"', rf'\1"{name}"', text
            )
        SOURCES.write_text(text)


if __name__ == "__main__":
    main()
