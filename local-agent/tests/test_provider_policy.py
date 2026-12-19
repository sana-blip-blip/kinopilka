import pytest

from kinopolka_agent.room_policy import RoomPolicyError, RoomProviderPolicy


def test_room_has_exactly_one_primary_and_ordered_fallbacks():
    policy = RoomProviderPolicy.create("gigachat", ["ollama"])
    assert policy.primary == "gigachat"
    assert policy.fallbacks == ("ollama",)
    assert policy.ordered_providers == ("gigachat", "ollama")


def test_room_policy_filters_to_agent_capabilities_without_reordering():
    policy = RoomProviderPolicy.create("gigachat", ["ollama"])
    assert policy.available_order({"ollama"}) == ("ollama",)


def test_primary_cannot_repeat_as_fallback():
    with pytest.raises(RoomPolicyError):
        RoomProviderPolicy.create("ollama", ["ollama"])


def test_fallbacks_must_be_unique():
    with pytest.raises(RoomPolicyError):
        RoomProviderPolicy.create("gigachat", ["ollama", "ollama"])


def test_unknown_provider_is_rejected():
    with pytest.raises(RoomPolicyError):
        RoomProviderPolicy.create("unknown", [])
