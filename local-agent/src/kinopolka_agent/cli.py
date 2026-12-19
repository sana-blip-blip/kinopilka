from __future__ import annotations

import argparse
import sys

from dotenv import load_dotenv

from .config import AgentConfig, ConfigError
from .providers.ollama import OllamaProvider


def main() -> None:
    parser = argparse.ArgumentParser(prog="kinopolka-agent")
    parser.add_argument("command", choices=["doctor"], help="Check local agent configuration")
    args = parser.parse_args()
    load_dotenv()
    try:
        config = AgentConfig.from_env()
    except ConfigError as exc:
        print(f"Configuration error: {exc}", file=sys.stderr)
        raise SystemExit(2)
    print(f"Profile: {config.profile_id}")
    print(f"Selected provider: {config.provider}")
    if config.provider == "ollama":
        ok, message = OllamaProvider(config.ollama_base_url).healthcheck()
        print(message)
        raise SystemExit(0 if ok else 1)
    print("GigaChat adapter is planned but not enabled in this foundation.")
    print("No API key was read or sent.")
    raise SystemExit(0)


if __name__ == "__main__":
    main()
