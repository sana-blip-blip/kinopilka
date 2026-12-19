import pytest

from kinopolka_agent.room_policy import RoomPolicyError, RoomProviderPolicy


def test_room_has_exactly_one_primary_and_ordered_fallbacks():
    policy = RoomProviderPolicy.create("gigachat", ["ollama"])
    assert policy.primary == "gigachat"
    assert policy.fallbacks == ("ollama",)
    assert policy.ordered_providers == ("gigachat", "ollama")


def test_agent_can_claim_only_the_provider_currently_assigned():
    policy = RoomProviderPolicy.create("gigachat", ["ollama"])
    assert policy.supports("gigachat", {"gigachat", "ollama"})
    assert not policy.supports("ollama", {"gigachat", "ollama"})
    assert policy.supports("ollama", {"gigachat", "ollama"}, failed_providers={"gigachat"})


def test_fallback_is_selected_only_after_primary_failure():
    policy = RoomProviderPolicy.create("gigachat", ["ollama"])
    assert policy.next_after_failure("gigachat") == "ollama"
    assert policy.next_after_failure("ollama") is None


def test_unknown_failed_provider_is_rejected():
    policy = RoomProviderPolicy.create("gigachat", ["ollama"])
    with pytest.raises(RoomPolicyError):
        policy.next_after_failure("unknown")


def test_primary_cannot_repeat_as_fallback():
    with pytest.raises(RoomPolicyError):
        RoomProviderPolicy.create("ollama", ["ollama"])


def test_fallbacks_must_be_unique():
    with pytest.raises(RoomPolicyError):
        RoomProviderPolicy.create("gigachat", ["ollama", "ollama"])


def test_unknown_provider_is_rejected():
    with pytest.raises(RoomPolicyError):
        RoomProviderPolicy.create("unknown", [])
