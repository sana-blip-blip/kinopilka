from __future__ import annotations

from dataclasses import dataclass

from .config import SUPPORTED_PROVIDERS


class RoomPolicyError(ValueError):
    pass


@dataclass(frozen=True)
class RoomProviderPolicy:
    """Room-wide provider order: exactly one primary, then zero or more fallbacks."""

    primary: str
    fallbacks: tuple[str, ...] = ()

    @classmethod
    def create(cls, primary: str, fallbacks: list[str] | tuple[str, ...] = ()) -> "RoomProviderPolicy":
        primary_id = primary.strip().lower()
        fallback_ids = tuple(item.strip().lower() for item in fallbacks)
        if primary_id not in SUPPORTED_PROVIDERS:
            raise RoomPolicyError(f"Unsupported primary provider: {primary_id}")
        if any(item not in SUPPORTED_PROVIDERS for item in fallback_ids):
            raise RoomPolicyError("One or more fallback providers are unsupported")
        if len(fallback_ids) != len(set(fallback_ids)):
            raise RoomPolicyError("Fallback providers must be unique")
        if primary_id in fallback_ids:
            raise RoomPolicyError("Primary provider cannot also be a fallback")
        return cls(primary=primary_id, fallbacks=fallback_ids)

    @property
    def ordered_providers(self) -> tuple[str, ...]:
        return (self.primary, *self.fallbacks)

    def available_order(self, supported_by_agent: set[str] | frozenset[str]) -> tuple[str, ...]:
        """Filter room order to providers this agent can serve, preserving priority."""
        return tuple(provider for provider in self.ordered_providers if provider in supported_by_agent)
