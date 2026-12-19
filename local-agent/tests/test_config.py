import pytest

from kinopolka_agent.config import AgentConfig, ConfigError


def test_config_accepts_one_or_multiple_enabled_providers():
    config = AgentConfig.from_env({
        "KINOPOLKA_PROFILE_ID": "A",
        "KINOPOLKA_ENABLED_PROVIDERS": "gigachat,ollama,gigachat",
    })
    assert config.profile_id == "A"
    assert config.enabled_providers == ("gigachat", "ollama")
    assert config.ollama_base_url == "http://127.0.0.1:11434"


def test_config_rejects_non_loopback_ollama():
    with pytest.raises(ConfigError):
        AgentConfig.from_env({"KINOPOLKA_PROFILE_ID": "B", "OLLAMA_BASE_URL": "http://0.0.0.0:11434"})


def test_config_rejects_unknown_provider():
    with pytest.raises(ConfigError):
        AgentConfig.from_env({"KINOPOLKA_PROFILE_ID": "A", "KINOPOLKA_ENABLED_PROVIDERS": "unknown"})


def test_config_requires_at_least_one_provider():
    with pytest.raises(ConfigError):
        AgentConfig.from_env({"KINOPOLKA_PROFILE_ID": "A", "KINOPOLKA_ENABLED_PROVIDERS": " , "})


def test_config_rejects_non_supabase_queue_url_and_secret_key():
    base = {
        "KINOPOLKA_PROFILE_ID": "A",
        "SUPABASE_URL": "https://example.supabase.co",
        "SUPABASE_PUBLISHABLE_KEY": "sb_publishable_test_123456",
        "KINOPOLKA_ROOM_ID": "room-01",
        "KINOPOLKA_ROOM_TOKEN": "a" * 64,
        "KINOPOLKA_AGENT_ID": "agent-pc-test",
    }
    with pytest.raises(ConfigError):
        AgentConfig.from_env({**base, "SUPABASE_URL": "https://example.com"})
    with pytest.raises(ConfigError):
        AgentConfig.from_env({**base, "SUPABASE_PUBLISHABLE_KEY": "sb_secret_test_123456"})
    config = AgentConfig.from_env(base)
    assert config.supabase_url == "https://example.supabase.co"
