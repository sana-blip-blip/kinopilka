import pytest

from kinopolka_agent.queue_client import QueueClientError, SupabaseQueueClient


def client():
    return SupabaseQueueClient(
        "https://example.supabase.co",
        "sb_publishable_test_123456",
        "room-01",
        "a" * 64,
    )


def test_queue_client_rejects_service_role_key():
    with pytest.raises(ValueError):
        SupabaseQueueClient(
            "https://example.supabase.co",
            "service_role_secret",
            "room-01",
            "a" * 64,
        )


def test_queue_client_rejects_untrusted_supabase_host_and_secret_key():
    with pytest.raises(ValueError):
        SupabaseQueueClient("https://example.com", "sb_publishable_test_123456", "room-01", "a" * 64)
    with pytest.raises(ValueError):
        SupabaseQueueClient("https://example.supabase.co", "sb_secret_test_123456", "room-01", "a" * 64)


def test_queue_client_rejects_non_https_and_invalid_token():
    with pytest.raises(ValueError):
        SupabaseQueueClient("http://example.supabase.co", "sb_publishable_test_123456", "room-01", "a" * 64)
    with pytest.raises(ValueError):
        SupabaseQueueClient("https://example.supabase.co", "sb_publishable_test_123456", "room-01", "not-a-token")


def test_room_categories_are_read_from_shared_room_data(monkeypatch):
    queue = client()
    monkeypatch.setattr(queue, "_request", lambda *args, **kwargs: [{"data": {
        "categories": {"movie": {}, "series": {}, "anime": {}, "game": {}}
    }}])
    assert queue.room_categories() == {"movie", "series", "anime", "game"}


def test_room_categories_reject_missing_or_invalid_data(monkeypatch):
    queue = client()
    monkeypatch.setattr(queue, "_request", lambda *args, **kwargs: [{"data": {}}])
    with pytest.raises(QueueClientError):
        queue.room_categories()


def test_claim_accepts_one_job_or_no_job(monkeypatch):
    queue = client()
    monkeypatch.setattr(queue, "_request", lambda *args, **kwargs: [])
    assert queue.claim("agent-pc-a", ("ollama",)) is None
    expected = {"job_id": "job-1", "assigned_provider": "ollama"}
    monkeypatch.setattr(queue, "_request", lambda *args, **kwargs: [expected])
    assert queue.claim("agent-pc-a", ("ollama",)) == expected


def test_claim_rejects_unexpected_payload(monkeypatch):
    queue = client()
    monkeypatch.setattr(queue, "_request", lambda *args, **kwargs: {"job_id": "job-1"})
    with pytest.raises(QueueClientError):
        queue.claim("agent-pc-a", ("ollama",))
