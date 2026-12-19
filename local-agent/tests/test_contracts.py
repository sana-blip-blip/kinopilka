import pytest

from kinopolka_agent.contracts import ContractError, MetadataDraft, MetadataRequest, validate_public_https_url


def test_request_accepts_title_and_https_source():
    task = MetadataRequest.create("  Arrival  ", "movie", "https://example.com/title/arrival")
    assert task.title == "Arrival"
    assert task.source_url == "https://example.com/title/arrival"


@pytest.mark.parametrize("url", [
    "http://example.com",
    "https://localhost/admin",
    "https://127.0.0.1/",
    "https://192.168.1.1/",
    "https://user:pass@example.com/",
    "https://example.com:8443/",
    "https://example.com:badport/",
])
def test_rejects_unsafe_urls(url):
    with pytest.raises(ContractError):
        validate_public_https_url(url)


def test_draft_accepts_only_allowed_category_and_bounded_fields():
    draft = MetadataDraft.from_dict({
        "title": "Arrival",
        "category": "movies",
        "description": "A science-fiction film.",
        "duration": "116 мин.",
        "release_year": 2016,
        "poster_url": "https://image.example/poster.jpg",
    }, {"movies", "series", "games"})
    assert draft.title == "Arrival"
    assert draft.release_year == 2016


def test_draft_rejects_unknown_category_and_extra_fields():
    with pytest.raises(ContractError):
        MetadataDraft.from_dict({"title": "X", "category": "unknown"}, {"movies"})
    with pytest.raises(ContractError):
        MetadataDraft.from_dict({"title": "X", "category": "movies", "api_key": "secret"}, {"movies"})
