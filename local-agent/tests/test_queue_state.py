import pytest

from kinopolka_agent.queue_state import JobState, QueueStateError
from kinopolka_agent.room_policy import RoomProviderPolicy


def policy():
    return RoomProviderPolicy.create("gigachat", ["ollama"])


def test_primary_is_claimed_before_fallback():
    job = JobState(policy())
    with pytest.raises(QueueStateError):
        job.claim("agent-ollama", {"ollama"})
    claimed = job.claim("agent-giga", {"gigachat"})
    assert claimed.assigned_provider == "gigachat"


def test_fallback_becomes_claimable_only_after_primary_failure():
    job = JobState(policy()).claim("agent-giga", {"gigachat"})
    queued = job.fail("agent-giga")
    assert queued.next_provider == "ollama"
    assert queued.claim("agent-ollama", {"ollama"}).assigned_provider == "ollama"


def test_fallback_becomes_claimable_after_primary_timeout():
    job = JobState(policy()).claim("agent-giga", {"gigachat"})
    queued = job.timeout()
    assert queued.next_provider == "ollama"
    assert queued.claim("agent-ollama", {"ollama"}).assigned_provider == "ollama"


def test_only_lease_owner_can_fail_or_complete():
    job = JobState(policy()).claim("agent-giga", {"gigachat"})
    with pytest.raises(QueueStateError):
        job.fail("agent-other")
    with pytest.raises(QueueStateError):
        job.complete("agent-other")


def test_success_does_not_run_fallback():
    job = JobState(policy()).claim("agent-giga", {"gigachat"})
    ready = job.complete("agent-giga")
    assert ready.status == "draft_ready"
    assert ready.next_provider == "gigachat"
    with pytest.raises(QueueStateError):
        ready.claim("agent-ollama", {"ollama"})


def test_all_provider_failures_finish_job():
    first = JobState(policy()).claim("agent-giga", {"gigachat"}).fail("agent-giga")
    second = first.claim("agent-ollama", {"ollama"}).fail("agent-ollama")
    assert second.status == "failed"
    assert second.next_provider is None
