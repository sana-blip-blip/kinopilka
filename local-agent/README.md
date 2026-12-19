# Kinopolka local AI agent

The local agent handles metadata-generation tasks for Kinopolka rooms. The room keeps exactly one primary provider and an ordered fallback list. Each connected computer contributes its own local compute resources or its own provider credentials.

## End-user installation rule

**A normal user must not install Python, pip, Ollama, llama.cpp, CUDA Toolkit, Git, Node.js, model files, or dependencies manually.**

The target release is one Windows application installer. The app will bundle its application runtime, manage the local inference engine and model automatically, and keep user data separate from program files. Read [DISTRIBUTION.md](DISTRIBUTION.md) for the required architecture and release acceptance criteria.

The current Python CLI is a development/CI implementation, not the finished end-user installer. Do not use the CLI quick-start below as an end-user setup guide. The managed desktop installer is not yet published.

## Current implementation

The Python package currently contains:

- Configuration validation and local-only Ollama diagnostics.
- GigaChat connection/model-list diagnostics and structured JSON generation through the official SDK. Credentials use the OS credential store.
- Room policy validation: exactly one primary provider, unique ordered fallbacks, and explicit next-provider selection after a failed attempt.
- Metadata request/draft contracts with strict output fields, size limits, room category allowlist, and public HTTPS URL validation.
- Shared generation pipeline plus Ollama JSON mode and GigaChat JSON response adapter.
- Supabase outbound HTTPS queue client and polling worker.
- Room-wide primary/fallback controls, task enqueue UI, queue status and draft JSON preview in the website.

The local AI runtime is still the legacy Ollama integration in the developer package. The managed llama.cpp runtime, desktop UI, automatic model provisioning, updater and one-click installer are not yet implemented.

## Queue deployment status

The SQL migration at supabase/migrations/202612190001_ai_queue.sql is prepared and has an isolated PostgreSQL smoke test. It has **not** been applied to the live Supabase project. Do not enable the worker against the live room before reviewing and applying that migration.

## Developer workflow only

Contributors can work with the Python package and its tests using the version and commands defined in the repository's CI workflow. This workflow is intentionally separate from the end-user desktop installer.

Keep local environment files and room configuration files private. Never commit room capability tokens, provider credentials, Supabase secret/service-role keys, or other secrets.

## Current limitations

- The managed desktop distribution is not ready for end users.
- The queue migration has not been applied to the live Supabase project.
- Drafts are displayed as JSON for review; applying a draft into the media library remains separate work.
- The A/B profile switcher is a display/attribution choice, not authentication.
- Kinopoisk and broader metadata-source integrations are not connected yet.
- Generation currently creates a preliminary draft from the supplied title/URL context. Verified external metadata retrieval and source adapters remain future work.
