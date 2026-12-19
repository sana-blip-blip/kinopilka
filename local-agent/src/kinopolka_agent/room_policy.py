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

    def supports(
        self,
        provider: str,
        agent_providers: set[str] | frozenset[str],
        failed_providers: set[str] | frozenset[str] = frozenset(),
    ) -> bool:
        """An agent may claim only the first provider not already recorded as failed."""
        order = self.ordered_providers
        if provider not in order or provider not in agent_providers:
            return False
        index = order.index(provider)
        return all(previous in failed_providers for previous in order[:index])

    def next_after_failure(self, failed_provider: str) -> str | None:
        """Return the next provider only after the current attempt has failed/timed out."""
        try:
            index = self.ordered_providers.index(failed_provider)
        except ValueError as exc:
            raise RoomPolicyError("Failed provider is not part of this room policy") from exc
        next_index = index + 1
        return self.ordered_providers[next_index] if next_index < len(self.ordered_providers) else None
