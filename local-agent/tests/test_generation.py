import json
import pytest

from kinopolka_agent.contracts import MetadataRequest
from kinopolka_agent.generation import GenerationError, generate_metadata_draft


class FakeProvider:
    def __init__(self, response):
        self.response = response
        self.prompt = None

    def generate_json(self, prompt, model=None):
        self.prompt = prompt
        return self.response


def test_generation_returns_validated_draft():
    provider = FakeProvider(json.dumps({
        "title": "Arrival",
        "category": "movies",
        "description": "",
        "duration": "",
        "release_year": 2016,
        "poster_url": None,
    }))
    task = MetadataRequest.create("Arrival", "movie")
    draft = generate_metadata_draft(provider, task, {"movies", "series"}, model="test-model")
    assert draft.title == "Arrival"
    assert '"entity_type": "movie"' in provider.prompt


def test_generation_rejects_malformed_or_unsafe_output():
    task = MetadataRequest.create("Arrival", "movie")
    with pytest.raises(GenerationError):
        generate_metadata_draft(FakeProvider("not json"), task, {"movies"})
    with pytest.raises(GenerationError):
        generate_metadata_draft(FakeProvider('{"title":"X","category":"movies","api_key":"oops"}'), task, {"movies"})
