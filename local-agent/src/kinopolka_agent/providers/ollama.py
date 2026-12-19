from __future__ import annotations

import json
from urllib.error import URLError, HTTPError
from urllib.request import Request, urlopen


class OllamaProvider:
    name = "ollama"

    def __init__(self, base_url: str, timeout: float = 4.0) -> None:
        self.base_url = base_url.rstrip("/")
        self.timeout = timeout

    def healthcheck(self) -> tuple[bool, str]:
        request = Request(f"{self.base_url}/api/tags", headers={"Accept": "application/json"})
        try:
            with urlopen(request, timeout=self.timeout) as response:
                if response.status != 200:
                    return False, f"Ollama вернула HTTP {response.status}"
                payload = json.loads(response.read(1_000_000).decode("utf-8"))
            models = payload.get("models", []) if isinstance(payload, dict) else []
            names = [str(item.get("name", "")) for item in models if isinstance(item, dict) and item.get("name")]
            if names:
                return True, "Ollama доступна. Модели: " + ", ".join(names[:8])
            return True, "Ollama доступна, установленных моделей не найдено."
        except HTTPError as exc:
            return False, f"Ollama вернула HTTP {exc.code}"
        except (URLError, TimeoutError, OSError):
            return False, "Ollama не отвечает на локальном адресе."
        except (ValueError, UnicodeDecodeError):
            return False, "Ollama вернула некорректный ответ."
