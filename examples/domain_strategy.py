#!/usr/bin/env python3
"""Example Chrome Max strategy adapter: forward a domain document as MODE/DOMAIN lines."""

from pathlib import Path
import re
import sys


DOMAIN_RE = re.compile(r"^(?:[A-Za-z0-9-]+\.)+[A-Za-z]{2,}$")


def main() -> int:
    if len(sys.argv) != 2:
        print("usage: domain_strategy.py DOMAINS_FILE", file=sys.stderr)
        return 2

    print("MODE=services")
    for raw_line in Path(sys.argv[1]).read_text(encoding="utf-8").splitlines():
        domain = raw_line.split("#", 1)[0].strip()
        if domain and DOMAIN_RE.fullmatch(domain):
            print(f"DOMAIN={domain}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
