from __future__ import annotations

import json
import keyring
import os
from gigachat import GigaChat


KEYRING_SERVICE = "Kinopolka.LocalAgent"
KEYRING_ACCOUNT_PREFIX = "gigachat:"


class GigaChatProvider:
    name = "gigachat"

    def __init__(self, profile_id: str, timeout: float = 20.0) -> None:
        self.profile_id = profile_id
        self.timeout = timeout

    @property
    def account(self) -> str:
        return f"{KEYRING_ACCOUNT_PREFIX}{self.profile_id}"

    def save_key(self, value: str) -> None:
        key = value.strip()
        if not key or len(key) > 4096 or any(ch.isspace() for ch in key):
            raise ValueError("Некорректный ключ GigaChat")
        keyring.set_password(KEYRING_SERVICE, self.account, key)

    def delete_key(self) -> None:
        try:
            keyring.delete_password(KEYRING_SERVICE, self.account)
        except keyring.errors.PasswordDeleteError:
            pass

    def _get_key(self) -> str | None:
        return keyring.get_password(KEYRING_SERVICE, self.account)

    def _client(self, model: str | None = None) -> GigaChat:
        credentials = self._get_key()
        if not credentials:
            raise RuntimeError("Ключ GigaChat для этого профиля ещё не сохранён.")
        return GigaChat(
            credentials=credentials,
            base_url="https://api.giga.chat/v1",
            scope="GIGACHAT_API_PERS",
            model=model,
            verify_ssl_certs=True,
            ca_bundle_file=os.getenv("GIGACHAT_CA_BUNDLE_FILE") or None,
            timeout=self.timeout,
        )

    def healthcheck(self) -> tuple[bool, str]:
        try:
            with self._client() as client:
                models = client.get_models()
            names = [str(item.id_) for item in getattr(models, "data", []) if getattr(item, "id_", None)]
            if names:
                return True, "GigaChat API доступен. Модели: " + ", ".join(names[:8])
            return True, "GigaChat API доступен, список моделей пуст."
        except Exception as exc:
            return False, f"Не удалось проверить GigaChat API ({type(exc).__name__}). Проверь ключ и сертификаты Минцифры."

    def generate_json(self, prompt: str, model: str | None = None) -> str:
        if not model:
            raise ValueError("Для GigaChat нужно выбрать модель из списка API")
        try:
            with self._client(model=model) as client:
                response = client.chat.create({
                    "model": model,
                    "messages": [{"role": "user", "content": prompt}],
                    "temperature": 0.1,
                    "max_tokens": 1200,
                })
            content = response.choices[0].message.content
            if not isinstance(content, str) or not content.strip():
                raise RuntimeError("GigaChat вернул пустой ответ")
            # Require strict JSON; do not strip markdown fences or guess at malformed output.
            json.loads(content)
            return content
        except Exception as exc:
            if isinstance(exc, (ValueError, RuntimeError)):
                raise
            raise RuntimeError(f"GigaChat generation failed ({type(exc).__name__})") from None
