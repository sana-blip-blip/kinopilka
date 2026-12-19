from __future__ import annotations

from typing import Protocol


class Provider(Protocol):
    name: str

    def healthcheck(self) -> tuple[bool, str]:
        """Return availability and a short, user-safe status message."""
