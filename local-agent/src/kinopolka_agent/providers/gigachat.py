from __future__ import annotations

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

    def healthcheck(self) -> tuple[bool, str]:
        credentials = self._get_key()
        if not credentials:
            return False, "Ключ GigaChat для этого профиля ещё не сохранён."
        try:
            with GigaChat(
                credentials=credentials,
                base_url="https://api.giga.chat/v1",
                scope="GIGACHAT_API_PERS",
                verify_ssl_certs=True,
                ca_bundle_file=os.getenv("GIGACHAT_CA_BUNDLE_FILE") or None,
                timeout=self.timeout,
            ) as client:
                models = client.get_models()
            names = [str(item.id_) for item in getattr(models, "data", []) if getattr(item, "id_", None)]
            if names:
                return True, "GigaChat API доступен. Модели: " + ", ".join(names[:8])
            return True, "GigaChat API доступен, список моделей пуст."
        except Exception as exc:
            # Do not print exception details: SDK errors may include request metadata.
            return False, f"Не удалось проверить GigaChat API ({type(exc).__name__}). Проверь ключ и сертификаты Минцифры."
