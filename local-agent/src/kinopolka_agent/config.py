from __future__ import annotations

import os
from dataclasses import dataclass
from urllib.parse import urlparse

SUPPORTED_PROVIDERS = frozenset({"ollama", "gigachat"})


class ConfigError(ValueError):
    pass


@dataclass(frozen=True)
class AgentConfig:
    profile_id: str
    enabled_providers: tuple[str, ...]
    ollama_base_url: str
    ollama_model: str | None = None

    @classmethod
    def from_env(cls, env: dict[str, str] | None = None) -> "AgentConfig":
        values = os.environ if env is None else env
        profile_id = values.get("KINOPOLKA_PROFILE_ID", "").strip().upper()
        if profile_id not in {"A", "B"}:
            raise ConfigError("KINOPOLKA_PROFILE_ID must be A or B")

        raw_providers = values.get("KINOPOLKA_ENABLED_PROVIDERS", "ollama")
        providers = tuple(dict.fromkeys(part.strip().lower() for part in raw_providers.split(",") if part.strip()))
        if not providers:
            raise ConfigError("Enable at least one provider in KINOPOLKA_ENABLED_PROVIDERS")
        unknown = set(providers) - SUPPORTED_PROVIDERS
        if unknown:
            raise ConfigError("Unsupported providers: " + ", ".join(sorted(unknown)))

        base_url = values.get("OLLAMA_BASE_URL", "http://127.0.0.1:11434").strip().rstrip("/")
        _validate_local_ollama_url(base_url)
        model = values.get("OLLAMA_MODEL", "").strip() or None
        return cls(profile_id, providers, base_url, model)


def _validate_local_ollama_url(value: str) -> None:
    parsed = urlparse(value)
    if parsed.scheme != "http" or parsed.hostname not in {"127.0.0.1", "localhost", "::1"}:
        raise ConfigError("Ollama must use plain HTTP on loopback only (127.0.0.1/localhost/::1)")
    if parsed.username or parsed.password or parsed.query or parsed.fragment:
        raise ConfigError("OLLAMA_BASE_URL must not contain credentials, query, or fragment")
    if parsed.path not in {"", "/"}:
        raise ConfigError("OLLAMA_BASE_URL must be an origin without a path")
