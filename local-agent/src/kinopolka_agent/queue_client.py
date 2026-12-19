from __future__ import annotations

import json
import re
from typing import Any
from urllib.error import HTTPError, URLError
from urllib.parse import urlencode, urlparse
from urllib.request import Request, urlopen

from .config import _is_public_supabase_key


class QueueClientError(RuntimeError):
    pass


class SupabaseQueueClient:
    """Small outbound-only PostgREST client for the room-scoped AI queue."""

    def __init__(
        self,
        project_url: str,
        publishable_key: str,
        room_id: str,
        room_token: str,
        timeout: float = 15.0,
    ) -> None:
        base = project_url.strip().rstrip("/")
        try:
            parsed = urlparse(base)
            port = parsed.port
        except ValueError:
            raise ValueError("SUPABASE_URL is malformed") from None
        host = (parsed.hostname or "").lower()
        if (
            len(base) > 300
            or parsed.scheme != "https"
            or not re.fullmatch(r"[a-z0-9-]+\.supabase\.co", host)
            or parsed.username or parsed.password or port
            or parsed.path or parsed.query or parsed.fragment
        ):
            raise ValueError("SUPABASE_URL must be an HTTPS Supabase project URL")
        if not _is_public_supabase_key(publishable_key):
            raise ValueError("A public anon/publishable key is required; secret/service-role keys are forbidden")
        if not re.fullmatch(r"[A-Za-z0-9_-]{2,64}", room_id):
            raise ValueError("Invalid room ID")
        if not re.fullmatch(r"[A-Fa-f0-9]{64}", room_token):
            raise ValueError("Room token must contain 64 hexadecimal characters")
        self.base_url = base
        self.key = publishable_key
        self.room_id = room_id
        self.room_token = room_token
        self.timeout = timeout

    def _request(self, method: str, path: str, payload: dict[str, Any] | None = None) -> Any:
        url = f"{self.base_url}/rest/v1/{path.lstrip('/')}"
        data = None if payload is None else json.dumps(payload, ensure_ascii=False).encode("utf-8")
        headers = {
            "apikey": self.key,
            "Authorization": f"Bearer {self.key}",
            "x-kinopolka-room-token": self.room_token,
            "Accept": "application/json",
        }
        if data is not None:
            headers["Content-Type"] = "application/json"
        request = Request(url, data=data, headers=headers, method=method)
        try:
            with urlopen(request, timeout=self.timeout) as response:
                raw = response.read(1_000_000)
            if not raw:
                return None
            return json.loads(raw.decode("utf-8"))
        except HTTPError as exc:
            # Do not echo response bodies: database errors can contain private values.
            raise QueueClientError(f"Supabase queue returned HTTP {exc.code}") from None
        except (URLError, TimeoutError, OSError):
            raise QueueClientError("Could not reach the Supabase queue") from None
        except (ValueError, UnicodeDecodeError):
            raise QueueClientError("Supabase queue returned invalid JSON") from None

    def room_categories(self) -> set[str]:
        query = urlencode({"room_id": f"eq.{self.room_id}", "select": "data"})
        rows = self._request("GET", f"kinopolka_rooms?{query}")
        if not isinstance(rows, list) or not rows or not isinstance(rows[0], dict):
            raise QueueClientError("Room data is unavailable")
        data = rows[0].get("data")
        categories = data.get("categories") if isinstance(data, dict) else None
        if not isinstance(categories, dict):
            raise QueueClientError("Room categories are missing or invalid")
        keys = {
            key for key in categories
            if isinstance(key, str) and re.fullmatch(r"[a-z0-9_-]{1,48}", key)
        }
        if not keys:
            raise QueueClientError("Room has no valid categories")
        return keys

    def claim(self, agent_id: str, supported_providers: tuple[str, ...], lease_seconds: int = 180) -> dict[str, Any] | None:
        result = self._request("POST", "rpc/kinopolka_claim_ai_job", {
            "p_room_id": self.room_id,
            "p_agent_id": agent_id,
            "p_supported_providers": list(supported_providers),
            "p_lease_seconds": lease_seconds,
        })
        if result is None or result == []:
            return None
        if not isinstance(result, list) or len(result) != 1 or not isinstance(result[0], dict):
            raise QueueClientError("Queue claim returned an unexpected response")
        return result[0]

    def complete(self, job_id: str, agent_id: str, draft: dict[str, Any]) -> None:
        result = self._request("POST", "rpc/kinopolka_complete_ai_job", {
            "p_job_id": job_id,
            "p_agent_id": agent_id,
            "p_draft": draft,
        })
        if result is not True:
            raise QueueClientError("Queue did not accept the completed draft")

    def fail(self, job_id: str, agent_id: str, error_code: str = "provider_failed") -> str:
        result = self._request("POST", "rpc/kinopolka_fail_ai_job", {
            "p_job_id": job_id,
            "p_agent_id": agent_id,
            "p_error_code": error_code[:80],
        })
        if not isinstance(result, str):
            raise QueueClientError("Queue did not accept the failed attempt")
        return result
