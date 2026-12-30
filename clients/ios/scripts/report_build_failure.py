#!/usr/bin/env python3
"""Repeat actionable Xcode errors after its potentially enormous failure summary."""
from __future__ import annotations

import re
import sys
from pathlib import Path
from typing import Iterable

ERROR = re.compile(r"\berror:", re.IGNORECASE)
ANSI = re.compile(r"\x1b\[[0-?]*[ -/]*[@-~]")
MAX_ERRORS = 12
MAX_LENGTH = 1200


def first_errors(lines: Iterable[str]) -> list[str]:
    errors: list[str] = []
    seen: set[str] = set()
    for line in lines:
        message = ANSI.sub("", line).strip()
        if not ERROR.search(message) or message in seen:
            continue
        seen.add(message)
        errors.append(message[:MAX_LENGTH])
        if len(errors) == MAX_ERRORS:
            break
    return errors


def annotation(message: str) -> str:
    escaped = message.replace("%", "%25").replace("\r", "%0D").replace("\n", "%0A")
    return "::error title=Xcode build failed::" + escaped


def main() -> None:
    log_path = Path(sys.argv[1])
    with log_path.open(encoding="utf-8", errors="replace") as log:
        errors = first_errors(log)
    for message in errors:
        print(annotation(message))
    if not errors:
        print(annotation("No 'error:' diagnostic found. Download ios-diagnostics and inspect " + str(log_path) + "."))
    print("Full Xcode output: " + str(log_path) + " (ios-diagnostics artifact).")


if __name__ == "__main__":
    main()
