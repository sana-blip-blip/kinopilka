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
    gigachat_model: str | None = None
    supabase_url: str | None = None
    supabase_publishable_key: str | None = None
    room_id: str | None = None
    room_token: str | None = None
    agent_id: str | None = None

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
        gigachat_model = values.get("GIGACHAT_MODEL", "").strip() or None
        supabase_url = values.get("SUPABASE_URL", "").strip().rstrip("/") or None
        publishable_key = values.get("SUPABASE_PUBLISHABLE_KEY", "").strip() or None
        room_id = values.get("KINOPOLKA_ROOM_ID", "").strip() or None
        room_token = values.get("KINOPOLKA_ROOM_TOKEN", "").strip() or None
        agent_id = values.get("KINOPOLKA_AGENT_ID", "").strip() or None
        queue_values = (supabase_url, publishable_key, room_id, room_token, agent_id)
        if any(queue_values) and not all(queue_values):
            raise ConfigError("Queue setup requires SUPABASE_URL, SUPABASE_PUBLISHABLE_KEY, KINOPOLKA_ROOM_ID, KINOPOLKA_ROOM_TOKEN and KINOPOLKA_AGENT_ID")
        if room_id and not __import__("re").fullmatch(r"[A-Za-z0-9_-]{2,64}", room_id):
            raise ConfigError("KINOPOLKA_ROOM_ID has an invalid format")
        if room_token and not __import__("re").fullmatch(r"[A-Fa-f0-9]{64}", room_token):
            raise ConfigError("KINOPOLKA_ROOM_TOKEN must be 64 hexadecimal characters")
        if agent_id and not __import__("re").fullmatch(r"[A-Za-z0-9_-]{8,80}", agent_id):
            raise ConfigError("KINOPOLKA_AGENT_ID must be 8 to 80 letters, digits, '_' or '-'")
        if supabase_url and not supabase_url.startswith("https://"):
            raise ConfigError("SUPABASE_URL must use HTTPS")
        if publishable_key and "service_role" in publishable_key.lower():
            raise ConfigError("Do not use a Supabase service-role key in the local agent")
        return cls(profile_id, providers, base_url, model, gigachat_model, supabase_url, publishable_key, room_id, room_token, agent_id)


def _validate_local_ollama_url(value: str) -> None:
    parsed = urlparse(value)
    if parsed.scheme != "http" or parsed.hostname not in {"127.0.0.1", "localhost", "::1"}:
        raise ConfigError("Ollama must use plain HTTP on loopback only (127.0.0.1/localhost/::1)")
    if parsed.username or parsed.password or parsed.query or parsed.fragment:
        raise ConfigError("OLLAMA_BASE_URL must not contain credentials, query, or fragment")
    if parsed.path not in {"", "/"}:
        raise ConfigError("OLLAMA_BASE_URL must be an origin without a path")
