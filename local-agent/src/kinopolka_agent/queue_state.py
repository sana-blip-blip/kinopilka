from __future__ import annotations

from dataclasses import dataclass
from typing import Literal

from .room_policy import RoomPolicyError, RoomProviderPolicy

QueueStatus = Literal["queued", "processing", "draft_ready", "failed", "cancelled"]


class QueueStateError(ValueError):
    pass


@dataclass(frozen=True)
class JobState:
    policy: RoomProviderPolicy
    attempted: tuple[str, ...] = ()
    status: QueueStatus = "queued"
    assigned_provider: str | None = None
    lease_owner: str | None = None

    def __post_init__(self) -> None:
        if len(self.attempted) > len(self.policy.ordered_providers):
            raise QueueStateError("Attempt history exceeds provider order")
        if self.attempted != self.policy.ordered_providers[:len(self.attempted)]:
            raise QueueStateError("Providers must be attempted in configured order")
        if self.status == "processing" and (not self.assigned_provider or not self.lease_owner):
            raise QueueStateError("Processing jobs require a provider and lease owner")
        if self.status != "processing" and (self.assigned_provider or self.lease_owner):
            raise QueueStateError("Only processing jobs may hold a lease")

    @property
    def next_provider(self) -> str | None:
        index = len(self.attempted)
        return self.policy.ordered_providers[index] if index < len(self.policy.ordered_providers) else None

    def claim(self, agent_id: str, supported_providers: set[str] | frozenset[str]) -> "JobState":
        if self.status != "queued":
            raise QueueStateError("Only queued jobs can be claimed")
        if not agent_id or len(agent_id) > 80:
            raise QueueStateError("Invalid agent ID")
        provider = self.next_provider
        if provider is None or provider not in supported_providers:
            raise QueueStateError("This agent cannot serve the next provider")
        return JobState(self.policy, self.attempted, "processing", provider, agent_id)

    def fail(self, agent_id: str) -> "JobState":
        self._assert_lease_owner(agent_id)
        attempted = (*self.attempted, self.assigned_provider)
        status: QueueStatus = "queued" if len(attempted) < len(self.policy.ordered_providers) else "failed"
        return JobState(self.policy, attempted, status)

    def complete(self, agent_id: str) -> "JobState":
        self._assert_lease_owner(agent_id)
        return JobState(self.policy, self.attempted, "draft_ready")

    def timeout(self) -> "JobState":
        if self.status != "processing" or not self.assigned_provider:
            raise QueueStateError("Only a processing job can time out")
        attempted = (*self.attempted, self.assigned_provider)
        status: QueueStatus = "queued" if len(attempted) < len(self.policy.ordered_providers) else "failed"
        return JobState(self.policy, attempted, status)

    def _assert_lease_owner(self, agent_id: str) -> None:
        if self.status != "processing" or self.lease_owner != agent_id:
            raise QueueStateError("Agent does not own the active job lease")
