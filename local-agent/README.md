# Kinopolka local autofill agent

The local agent is an independent optional component. Each room chooses exactly one primary AI provider and an ordered list of fallback providers. Each computer's agent advertises which providers it can serve; provider credentials stay on that computer.

- Room policy: one primary provider + zero or more ordered fallbacks.
- Local capabilities: configure Ollama, GigaChat, or both on each PC.
- GigaChat credentials are stored in the OS credential store.
- The agent communicates outward to Supabase over HTTPS; it does not expose a public port or Ollama endpoint.
- Supabase is the queue/relay because GitHub Pages is static hosting and cannot run a backend.
- The agent returns a validated draft for human approval; it does not silently write cards.

Read PLAN.md for architecture decisions, security constraints, implementation phases, and acceptance criteria.

## Current implementation

The Python 3.11+ package includes configuration validation, a local-only Ollama health/model diagnostic, and a GigaChat connection/model-list diagnostic. The `KINOPOLKA_ENABLED_PROVIDERS` setting describes local capabilities, not the room's primary/fallback priority.

The `RoomProviderPolicy` module validates one primary provider and unique ordered fallbacks. It is currently a tested policy model only; the site dropdown, cross-device queue routing, and automatic fallback execution are not implemented yet.

No model generation, background worker, Supabase queue, database migration, or site UI integration is implemented. No model is downloaded or started automatically.

## Windows quick start (diagnostics only)

1. Install Python 3.11 or newer.
2. Open PowerShell in this folder (`local-agent`).
3. Create and activate a virtual environment:

   ```powershell
   py -3.11 -m venv .venv
   .\.venv\Scripts\Activate.ps1
   ```

4. Install the local package:

   ```powershell
   python -m pip install -e ".[dev]"
   ```

5. Copy `.env.example` to `.env`. Set `KINOPOLKA_PROFILE_ID` to A or B and `KINOPOLKA_ENABLED_PROVIDERS` to the providers configured on this PC, e.g. `ollama,gigachat`.
6. For GigaChat, run `kinopolka-agent set-gigachat-key`; hidden input saves the key to Windows Credential Manager. Then run `kinopolka-agent doctor`.
7. Run `kinopolka-agent doctor` to check every locally enabled provider.

Use `kinopolka-agent delete-gigachat-key` to remove the locally stored credential.

Keep `.env` private. It is ignored by Git. Never put GigaChat credentials or Supabase secret/service-role keys in the repository, browser storage, or queue.

## Current limitations

- No queue polling, database migration, provider generation, or site UI integration yet.
- The current A/B profile switcher in the website is a display/attribution choice, not authentication.
- Kinopoisk and broader metadata enrichment are intentionally deferred.