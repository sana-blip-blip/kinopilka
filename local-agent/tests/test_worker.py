from types import SimpleNamespace

from kinopolka_agent.config import AgentConfig
from kinopolka_agent.contracts import MetadataDraft
from kinopolka_agent.worker import QueueWorker


class FakeQueue:
    def __init__(self, job):
        self.job = job
        self.completed = []
        self.failed = []

    def room_categories(self):
        return {"movies", "series", "games"}

    def claim(self, agent_id, supported_providers):
        return self.job

    def complete(self, job_id, agent_id, draft):
        self.completed.append((job_id, agent_id, draft))

    def fail(self, job_id, agent_id, error_code):
        self.failed.append((job_id, agent_id, error_code))
        return "ollama"


def config():
    return AgentConfig(
        profile_id="A",
        enabled_providers=("ollama", "gigachat"),
        ollama_base_url="http://127.0.0.1:11434",
        ollama_model="qwen3:8b",
        gigachat_model="GigaChat",
        agent_id="agent-pc-test",
    )


def test_worker_completes_valid_draft(monkeypatch):
    queue = FakeQueue({
        "job_id": "job-1",
        "assigned_provider": "ollama",
        "title": "Arrival",
        "entity_type": "movie",
        "source_url": None,
    })
    worker = QueueWorker(config(), queue)
    monkeypatch.setattr(
        "kinopolka_agent.worker.generate_metadata_draft",
        lambda *args, **kwargs: MetadataDraft(
            title="Arrival", category="movies", description="Science fiction",
            duration="116 min", release_year=2016, poster_url=None,
        ),
    )
    assert worker.process_once() is True
    assert len(queue.completed) == 1
    assert queue.completed[0][2]["category"] == "movies"
    assert queue.failed == []


def test_worker_reports_provider_failure(monkeypatch):
    queue = FakeQueue({
        "job_id": "job-2",
        "assigned_provider": "gigachat",
        "title": "Arrival",
        "entity_type": "movie",
        "source_url": None,
    })
    worker = QueueWorker(config(), queue)

    def fail(*args, **kwargs):
        raise RuntimeError("provider unavailable")

    monkeypatch.setattr("kinopolka_agent.worker.generate_metadata_draft", fail)
    assert worker.process_once() is True
    assert queue.completed == []
    assert queue.failed == [("job-2", "agent-pc-test", "agent_or_provider_failed")]


def test_worker_returns_false_when_queue_is_empty():
    queue = FakeQueue(None)
    worker = QueueWorker(config(), queue)
    assert worker.process_once() is False
