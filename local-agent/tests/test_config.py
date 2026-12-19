import pytest

from kinopolka_agent.config import AgentConfig, ConfigError


def test_config_accepts_loopback_ollama():
    config = AgentConfig.from_env({"KINOPOLKA_PROFILE_ID": "A", "KINOPOLKA_PROVIDER": "ollama"})
    assert config.profile_id == "A"
    assert config.ollama_base_url == "http://127.0.0.1:11434"


def test_config_rejects_non_loopback_ollama():
    with pytest.raises(ConfigError):
        AgentConfig.from_env({"KINOPOLKA_PROFILE_ID": "B", "OLLAMA_BASE_URL": "http://0.0.0.0:11434"})


def test_config_rejects_unknown_provider():
    with pytest.raises(ConfigError):
        AgentConfig.from_env({"KINOPOLKA_PROFILE_ID": "A", "KINOPOLKA_PROVIDER": "unknown"})
