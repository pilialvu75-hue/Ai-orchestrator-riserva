"""Select an unpublished internal Windows QA build without outranking the signed feed.

An internal Setup is not a GitHub Release. Its numeric version must be newer
than the owner's verified installed build yet below the maximum already
published build, so the existing signed publisher's next monotonic build
remains newer. Never guess a slot when the feed has no room.
"""
import argparse
import json
from pathlib import Path
import re

MAX_BUILD = 2**31 - 1


def choose_slot(base: str, installed: str, published_tags: list[str]) -> dict:
    if re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", base) is None:
        raise ValueError("Invalid app version.")
    if re.fullmatch(r"[1-9][0-9]{0,9}", installed) is None:
        raise ValueError("Invalid installed build.")
    installed_build = int(installed)
    if installed_build > MAX_BUILD:
        raise ValueError("Installed build outside supported range.")

    pattern = re.compile(r"v" + re.escape(base) + r"(?:-[A-Za-z0-9._-]+)?\+([0-9]+)")
    used = set()
    for tag in published_tags:
        match = pattern.fullmatch(tag.strip())
        if match is None:
            continue
        build = int(match.group(1))
        if not 0 < build <= MAX_BUILD:
            raise ValueError("Published build outside supported range.")
        used.add(build)
    if not used:
        raise ValueError("No matching published releases.")
    published_floor = max(used)
    candidate = installed_build + 1
    while candidate < published_floor and candidate in used:
        candidate += 1
    if not installed_build < candidate < published_floor:
        raise ValueError("No internal QA build slot below the published floor.")
    return {
        "base": base,
        "installed_build": installed_build,
        "published_floor": published_floor,
        "internal_build": candidate,
    }


def main() -> None:
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--base", required=True)
    parser.add_argument("--installed", required=True)
    parser.add_argument("--published-tags", required=True, type=Path)
    args = parser.parse_args()
    try:
        # Windows PowerShell may emit an optional UTF-8 BOM.
        tags = args.published_tags.read_text(encoding="utf-8-sig").splitlines()
        result = choose_slot(args.base, args.installed, tags)
    except (OSError, ValueError) as error:
        parser.exit(2, f"Internal QA version refused: {error}\n")
    print(json.dumps(result, sort_keys=True))


if __name__ == "__main__":
    main()
