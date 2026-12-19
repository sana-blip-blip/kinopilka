from __future__ import annotations

import json
from urllib.error import URLError, HTTPError
from urllib.request import Request, urlopen


class OllamaProvider:
    name = "ollama"

    def __init__(self, base_url: str, timeout: float = 4.0, generation_timeout: float = 120.0) -> None:
        self.base_url = base_url.rstrip("/")
        self.timeout = timeout
        self.generation_timeout = generation_timeout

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

    def generate_json(self, prompt: str, model: str | None = None) -> str:
        if not model:
            raise ValueError("Для Ollama нужно указать установленную модель")
        payload = {
            "model": model,
            "messages": [{"role": "user", "content": prompt}],
            "stream": False,
            "format": "json",
            "options": {"temperature": 0.1},
        }
        request = Request(
            f"{self.base_url}/api/chat",
            data=json.dumps(payload, ensure_ascii=False).encode("utf-8"),
            headers={"Content-Type": "application/json", "Accept": "application/json"},
            method="POST",
        )
        try:
            with urlopen(request, timeout=self.generation_timeout) as response:
                result = json.loads(response.read(2_000_000).decode("utf-8"))
        except HTTPError as exc:
            raise RuntimeError(f"Ollama generation failed with HTTP {exc.code}") from None
        except (URLError, TimeoutError, OSError) as exc:
            raise RuntimeError("Ollama generation request failed") from None
        except (ValueError, UnicodeDecodeError) as exc:
            raise RuntimeError("Ollama returned invalid JSON") from None
        message = result.get("message", {}) if isinstance(result, dict) else {}
        content = message.get("content") if isinstance(message, dict) else None
        if not isinstance(content, str) or not content.strip():
            raise RuntimeError("Ollama returned an empty response")
        return content
