# Kinopolka local autofill agent

The local agent is an independent optional component. It will support multiple AI providers through adapters, initially local Ollama and remote GigaChat API.

- Each participant can choose a provider for their own profile.
- Provider credentials stay on that participant's computer, preferably in Windows Credential Manager.
- The agent communicates outward to Supabase over HTTPS; it does not expose a public port or Ollama endpoint.
- Supabase is the queue/relay because GitHub Pages is static hosting and cannot run a backend.
- The agent returns a validated draft for human approval; it does not silently write cards.

Read PLAN.md for architecture decisions, security constraints, implementation phases, and the compatibility check.

## Current implementation

Phase 1 scaffolding is in progress. The `doctor` command validates local configuration and, when Ollama is selected, checks the local `/api/tags` endpoint to list installed models. It does not generate text, download models, start Ollama, or connect to Supabase.

GigaChat is represented in the provider setting but its API adapter is not implemented yet. No GigaChat key is read or sent.

## Windows quick start (diagnostic only)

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

5. Copy `.env.example` to `.env`, then set `KINOPOLKA_PROFILE_ID` to A or B and `KINOPOLKA_PROVIDER` to ollama.
6. Run `kinopolka-agent doctor`.

Keep `.env` private. It is ignored by Git. Do not put a GigaChat key or a Supabase secret/service-role key in the repository. GigaChat key storage will use Windows Credential Manager when that adapter is implemented.

## Current limitations

- No queue polling, database migration, or site UI integration yet.
- The current A/B profile switcher in the website is a display/attribution choice, not authentication.
- The diagnostic checks only whether Ollama responds locally. It does not make model requests.