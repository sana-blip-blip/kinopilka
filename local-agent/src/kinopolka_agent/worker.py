from __future__ import annotations

import logging
import time
from typing import Callable

from .config import AgentConfig
from .contracts import MetadataRequest
from .generation import generate_metadata_draft
from .queue_client import QueueClientError, SupabaseQueueClient
from .providers.gigachat import GigaChatProvider
from .providers.ollama import OllamaProvider

LOGGER = logging.getLogger("kinopolka_agent.worker")


class QueueWorker:
    def __init__(self, config: AgentConfig, queue: SupabaseQueueClient) -> None:
        self.config = config
        self.queue = queue
        if not config.agent_id:
            raise ValueError("KINOPOLKA_AGENT_ID is required to run the worker")

    def _provider(self, provider_id: str):
        if provider_id == "ollama":
            return OllamaProvider(self.config.ollama_base_url), self.config.ollama_model
        if provider_id == "gigachat":
            return GigaChatProvider(self.config.profile_id), self.config.gigachat_model
        raise ValueError("Unsupported provider in queue")

    def process_once(self) -> bool:
        categories = self.queue.room_categories()
        job = self.queue.claim(self.config.agent_id, self.config.enabled_providers)
        if job is None:
            return False

        job_id = job.get("job_id")
        assigned = job.get("assigned_provider")
        try:
            if not isinstance(job_id, str) or assigned not in self.config.enabled_providers:
                raise ValueError("Queue returned an invalid job assignment")
            request = MetadataRequest.create(
                job.get("title", ""),
                job.get("entity_type", ""),
                job.get("source_url"),
            )
            provider, model = self._provider(assigned)
            draft = generate_metadata_draft(provider, request, categories, model=model)
            self.queue.complete(job_id, self.config.agent_id, {
                "title": draft.title,
                "category": draft.category,
                "description": draft.description,
                "duration": draft.duration,
                "release_year": draft.release_year,
                "poster_url": draft.poster_url,
            })
            LOGGER.info("Job completed; draft is waiting for room approval.")
        except Exception as exc:
            LOGGER.warning("Job failed (%s).", type(exc).__name__)
            if isinstance(job_id, str):
                try:
                    self.queue.fail(job_id, self.config.agent_id, "agent_or_provider_failed")
                except QueueClientError:
                    LOGGER.exception("Could not report the failed job to Supabase.")
        return True

    def run_forever(self, poll_seconds: float = 8.0) -> None:
        LOGGER.info("Worker started. Ctrl+C to stop.")
        while True:
            try:
                processed = self.process_once()
                if not processed:
                    time.sleep(poll_seconds)
            except QueueClientError as exc:
                LOGGER.warning("%s", exc)
                time.sleep(max(poll_seconds, 15.0))
            except KeyboardInterrupt:
                LOGGER.info("Worker stopped.")
                return
