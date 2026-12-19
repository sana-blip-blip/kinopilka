from __future__ import annotations

import argparse
import getpass
import sys

from dotenv import load_dotenv

from .config import AgentConfig, ConfigError
from .providers.gigachat import GigaChatProvider
from .providers.ollama import OllamaProvider
from .queue_client import SupabaseQueueClient
from .worker import QueueWorker


def main() -> None:
    parser = argparse.ArgumentParser(prog="kinopolka-agent")
    parser.add_argument(
        "command",
        choices=["doctor", "run-worker", "set-gigachat-key", "delete-gigachat-key"],
        help="Check configured providers or manage the local GigaChat credential",
    )
    args = parser.parse_args()
    load_dotenv()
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
