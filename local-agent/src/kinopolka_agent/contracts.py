from __future__ import annotations

import ipaddress
import re
from dataclasses import dataclass
from urllib.parse import urlparse


class ContractError(ValueError):
    pass


def validate_public_https_url(value: str | None) -> str | None:
    if value is None or value == "":
        return None
    if not isinstance(value, str) or len(value) > 2048:
        raise ContractError("URL must be a string of at most 2048 characters")
    parsed = urlparse(value.strip())
    if parsed.scheme != "https" or not parsed.hostname:
        raise ContractError("Only absolute HTTPS URLs are accepted")
    try:
        port = parsed.port
    except ValueError as exc:
        raise ContractError("URL port is invalid") from exc
    if parsed.username or parsed.password or port not in {None, 443}:
        raise ContractError("URL credentials and non-standard ports are not allowed")
    host = parsed.hostname.rstrip(".").lower()
    if host in {"localhost", "localhost.localdomain"} or host.endswith((".localhost", ".local", ".internal", ".lan")):
        raise ContractError("Local and internal hostnames are not allowed")
    try:
        address = ipaddress.ip_address(host)
    except ValueError:
        address = None
    if address is not None and (
        address.is_private or address.is_loopback or address.is_link_local
        or address.is_reserved or address.is_multicast or address.is_unspecified
    ):
        raise ContractError("Private or special-use IP addresses are not allowed")
    if parsed.fragment and len(parsed.fragment) > 512:
        raise ContractError("URL fragment is too long")
    return value.strip()


@dataclass(frozen=True)
class MetadataRequest:
    title: str
    entity_type: str
    source_url: str | None = None

    @classmethod
    def create(cls, title: str, entity_type: str, source_url: str | None = None) -> "MetadataRequest":
        clean_title = title.strip() if isinstance(title, str) else ""
        clean_type = entity_type.strip().lower() if isinstance(entity_type, str) else ""
        if not clean_title or len(clean_title) > 200:
            raise ContractError("Title must contain 1 to 200 characters")
        if clean_type not in {"movie", "series", "game", "book", "anime", "other"}:
            raise ContractError("Unsupported entity type")
        return cls(clean_title, clean_type, validate_public_https_url(source_url))


@dataclass(frozen=True)
class MetadataDraft:
    title: str
    category: str
    description: str = ""
    duration: str = ""
    release_year: int | None = None
    poster_url: str | None = None

    @classmethod
    def from_dict(cls, data: object, allowed_categories: set[str]) -> "MetadataDraft":
        if not isinstance(data, dict):
            raise ContractError("Provider result must be a JSON object")
        allowed_keys = {"title", "category", "description", "duration", "release_year", "poster_url"}
        if set(data) - allowed_keys:
            raise ContractError("Provider result contains unknown fields")
        title = data.get("title")
        category = data.get("category")
        description = data.get("description", "")
        duration = data.get("duration", "")
        year = data.get("release_year")
        poster_url = data.get("poster_url")
        if not isinstance(title, str) or not title.strip() or len(title.strip()) > 160:
            raise ContractError("Draft title must contain 1 to 160 characters")
        if not isinstance(category, str) or category not in allowed_categories:
            raise ContractError("Draft category is not in the room's category list")
        if not isinstance(description, str) or len(description) > 1200:
            raise ContractError("Draft description must be at most 1200 characters")
        if not isinstance(duration, str) or len(duration) > 80:
            raise ContractError("Draft duration must be at most 80 characters")
        if year is not None and (not isinstance(year, int) or isinstance(year, bool) or year < 1888 or year > 2100):
            raise ContractError("Draft release_year is invalid")
        safe_poster = validate_public_https_url(poster_url)
        return cls(title.strip(), category, description, duration, year, safe_poster)
