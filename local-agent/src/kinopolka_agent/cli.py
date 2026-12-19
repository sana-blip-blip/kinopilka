from __future__ import annotations

import argparse
import getpass
import json
import re
import socket
import sys
from pathlib import Path

from dotenv import load_dotenv, set_key

from .config import AgentConfig, ConfigError
from .providers.gigachat import GigaChatProvider
from .providers.ollama import OllamaProvider
from .queue_client import SupabaseQueueClient
from .worker import QueueWorker


def main() -> None:
    parser = argparse.ArgumentParser(prog="kinopolka-agent")
    parser.add_argument(
        "command",
        choices=["setup", "doctor", "run-worker", "set-gigachat-key", "delete-gigachat-key"],
        help="Check configured providers or manage the local GigaChat credential",
    )
    parser.add_argument("--config-file", default="", help="Private room config JSON downloaded from Kinopolka")
    args = parser.parse_args()
    load_dotenv()
    if args.command == "setup":
        env_path = Path.cwd() / ".env"
        print("Настройка локального агента Kinopolka. Секреты не попадут в GitHub.")
        room_values = {}
        if args.config_file:
            try:
                room_values = json.loads(Path(args.config_file).read_text(encoding="utf-8"))
                if not isinstance(room_values, dict):
                    raise ValueError("config must be an object")
            except (OSError, ValueError, UnicodeDecodeError) as exc:
                print(f"Не удалось прочитать конфигурацию комнаты ({type(exc).__name__}).", file=sys.stderr)
                raise SystemExit(2)
        profile = input("Локальный профиль A/B [A]: ").strip().upper() or "A"
        if profile not in {"A", "B"}:
            print("Профиль должен быть A или B.", file=sys.stderr)
            raise SystemExit(2)
        providers_raw = input("Провайдеры на этом ПК (ollama,gigachat) [ollama]: ").strip() or "ollama"
        providers = tuple(dict.fromkeys(x.strip().lower() for x in providers_raw.split(",") if x.strip()))
        if not providers or set(providers) - {"ollama", "gigachat"}:
            print("Допустимые провайдеры: ollama,gigachat.", file=sys.stderr)
            raise SystemExit(2)
        host_suffix = re.sub(r"[^a-z0-9_-]+", "-", socket.gethostname().lower()).strip("-_")[:60] or "local-pc"
        default_agent_id = "agent-" + host_suffix
        values = {
            "KINOPOLKA_PROFILE_ID": profile,
            "KINOPOLKA_ENABLED_PROVIDERS": ",".join(providers),
            "OLLAMA_BASE_URL": input("Ollama URL [http://127.0.0.1:11434]: ").strip() or "http://127.0.0.1:11434",
            "OLLAMA_MODEL": input("Имя установленной модели Ollama (если используется): ").strip(),
            "GIGACHAT_MODEL": input("Имя модели GigaChat (если используется): ").strip(),
            "SUPABASE_URL": str(room_values.get("supabase_url") or input("Supabase Project URL: ")).strip(),
            "SUPABASE_PUBLISHABLE_KEY": str(room_values.get("publishable_key") or getpass.getpass("Supabase publishable/anon key (ввод скрыт): ")).strip(),
            "KINOPOLKA_ROOM_ID": str(room_values.get("room_id") or input("Код комнаты Kinopolka: ")).strip(),
            "KINOPOLKA_ROOM_TOKEN": str(room_values.get("room_token") or getpass.getpass("Токен комнаты (ввод скрыт): ")).strip(),
            "KINOPOLKA_AGENT_ID": input(f"Уникальный ID этого ПК [{default_agent_id}]: ").strip() or default_agent_id,
        }
        try:
            AgentConfig.from_env(values)
        except ConfigError as exc:
            print(f"Проверь настройки: {exc}", file=sys.stderr)
            raise SystemExit(2)
        for key, value in values.items():
            set_key(str(env_path), key, value, quote_mode="always")
        if "gigachat" in providers:
            secret = getpass.getpass("GigaChat API key (ввод скрыт, можно оставить пустым): ").strip()
            if secret:
                GigaChatProvider(profile).save_key(secret)
        print(f"Настройки сохранены в {env_path}. Файл .env должен оставаться приватным.")
        print("Следующий шаг: kinopolka-agent doctor")
        return

    try:
        config = AgentConfig.from_env()
    except ConfigError as exc:
        print(f"Configuration error: {exc}", file=sys.stderr)
        raise SystemExit(2)

    if args.command == "run-worker":
        required = (config.supabase_url, config.supabase_publishable_key, config.room_id, config.room_token, config.agent_id)
        if not all(required):
            print("Queue is not configured. Fill the Supabase/KINOPOLKA values in .env.", file=sys.stderr)
            raise SystemExit(2)
        queue = SupabaseQueueClient(
            config.supabase_url,
            config.supabase_publishable_key,
            config.room_id,
            config.room_token,
        )
        QueueWorker(config, queue).run_forever()
        return

    if args.command == "set-gigachat-key":
        value = getpass.getpass("Вставь ключ авторизации GigaChat (ввод скрыт): ")
        try:
            GigaChatProvider(config.profile_id).save_key(value)
        except Exception as exc:
            print(f"Не удалось сохранить ключ в системном хранилище ({type(exc).__name__}).", file=sys.stderr)
            raise SystemExit(1)
        print("Ключ сохранён в системном хранилище учётных данных.")
        return

    if args.command == "delete-gigachat-key":
        try:
            GigaChatProvider(config.profile_id).delete_key()
        except Exception as exc:
            print(f"Не удалось удалить ключ ({type(exc).__name__}).", file=sys.stderr)
            raise SystemExit(1)
        print("Локальный ключ GigaChat удалён.")
        return

    print(f"Profile: {config.profile_id}")
    print("Enabled providers: " + ", ".join(config.enabled_providers))
    results: list[tuple[str, bool, str]] = []
    for provider_id in config.enabled_providers:
        if provider_id == "ollama":
            ok, message = OllamaProvider(config.ollama_base_url).healthcheck()
        else:
            ok, message = GigaChatProvider(config.profile_id).healthcheck()
        results.append((provider_id, ok, message))
        print(f"[{ 'OK' if ok else 'ERROR' }] {provider_id}: {message}")
    raise SystemExit(0 if all(item[1] for item in results) else 1)


if __name__ == "__main__":
    main()
