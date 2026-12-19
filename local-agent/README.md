# Kinopolka local autofill agent

The local agent is an independent optional component. Each room chooses exactly one primary AI provider and an ordered list of fallback providers. Each computer's agent advertises which providers it can serve; provider credentials stay on that computer.

- Room policy: one primary provider + zero or more ordered fallbacks.
- Local capabilities: configure Ollama, GigaChat, or both on each PC.
- GigaChat credentials are stored in the OS credential store.
- The agent communicates outward to Supabase over HTTPS; it does not expose a public port or Ollama endpoint.
- Supabase is the planned queue/relay because GitHub Pages is static hosting and cannot run a backend.
- Generated data is validated against an allowlisted draft schema and returned for human approval.

Read `PLAN.md` for architecture decisions, security constraints, implementation phases, and acceptance criteria.

## Current implementation

The Python 3.11+ package includes:

- Configuration validation and local-only Ollama health/model diagnostics.
- GigaChat connection/model-list diagnostics and structured JSON generation through the official SDK. The authorization key is stored in the OS credential store; TLS verification stays enabled.
- Room policy validation: exactly one primary provider, unique ordered fallbacks, and explicit next-provider selection only after a failed attempt.
- Metadata request/draft contracts with strict output fields, size limits, room category allowlist, and public HTTPS URL validation.
- Shared generation pipeline plus Ollama `/api/chat` JSON mode and GigaChat JSON response adapter.

The room provider policy is a tested model. A separate SQL migration defines room-wide provider settings, the AI job queue, provider-attempt history, RLS policies, atomic claim leases, timeout handling, and RPCs for completion/failure. The outbound Supabase HTTP client and polling worker are now implemented in this branch. The site now includes room-wide primary/fallback dropdowns, a manual task enqueue form, and a queue status/JSON draft preview. The migration is not applied to the live Supabase project.

## Windows quick start

1. Install Python 3.11 or 3.12.
2. Download/clone this repository and open PowerShell in `local-agent`.
3. In Kinopolka's cloud/settings window, click **Скачать конфигурацию для локального агента**. Place the downloaded `kinopolka-agent-room.json` in this `local-agent` folder. The file contains the room capability token; keep it private.
4. Run the one-command installer:

   ```powershell
   Set-ExecutionPolicy -Scope Process Bypass
   .\install.ps1
   ```

5. The setup wizard imports the room URL/key/token from that JSON file and asks for local providers, model names, and profile. If GigaChat is enabled, its API key is entered through hidden input and saved in Windows Credential Manager. The room values are stored in the local `.env` file, which is git-ignored.
6. Check providers:

   ```powershell
   .\.venv\Scripts\kinopolka-agent.exe doctor
   ```

7. After the queue SQL migration has been applied to the Supabase project, start the worker:

   ```powershell
   .\.venv\Scripts\kinopolka-agent.exe run-worker
   ```

Use `.\.venv\Scripts\kinopolka-agent.exe delete-gigachat-key` to remove the locally stored credential.

## Deploying the room queue

The website and worker cannot use the AI queue until this migration is applied manually:

1. Make sure the existing `public.kinopolka_rooms` table is present and contains `room_id`, `access_token`, and `data`. The normal Kinopolka cloud setup creates this table.
2. Open the Supabase project → **SQL Editor** → **New query**.
3. Copy the full contents of `supabase/migrations/202612190001_ai_queue.sql` from this repository and run it.
4. Return to Kinopolka, open cloud/settings, save the room AI provider policy, and download the local-agent room config.
5. Put `kinopolka-agent-room.json` in the `local-agent` folder on each PC, run `install.ps1`, then run `doctor` and `run-worker`.

The migration is additive and creates only AI-specific tables/functions/policies. It has not been applied to the user's live project by this change. Review the SQL before running it.

## Queue worker (requires the queue migration)

After the queue migration has been reviewed and applied, configure the Supabase values in `.env`:
- `SUPABASE_URL`: project URL.
- `SUPABASE_PUBLISHABLE_KEY`: public anon/publishable key only. Never use a service-role/secret key.
- `KINOPOLKA_ROOM_ID` and `KINOPOLKA_ROOM_TOKEN`: room connection details.
- `KINOPOLKA_AGENT_ID`: a unique 8–80 character ID for this computer.
- `KINOPOLKA_ENABLED_PROVIDERS`: providers actually available on this computer.
- `OLLAMA_MODEL` and/or `GIGACHAT_MODEL`: model IDs selected locally.

Then start the worker with:

```powershell
kinopolka-agent run-worker
```

The worker only makes outbound HTTPS requests to Supabase, claims jobs for locally enabled providers, validates generated drafts against the room's categories, and returns drafts for human approval. Stop it with Ctrl+C. Do not start it until the SQL migration is deployed and the website can create jobs/settings.

Keep `.env` private. It is ignored by Git. Never put GigaChat credentials or Supabase secret/service-role keys in the repository, browser storage, or queue.

## Limitations

- The queue SQL migration is prepared in PR #3 and has an isolated PostgreSQL smoke test; it has not been applied to the live Supabase project.
- The Supabase HTTP client, polling worker, room policy UI, task enqueue flow, and draft acceptance are implemented. The live worker remains disabled until the SQL migration is reviewed and applied.
- The site can configure room provider policy and enqueue title-based jobs after the queue migration is applied. Drafts are currently displayed as JSON for review; applying a draft into the media library is a separate follow-up.
- The current A/B profile switcher in the website is a display/attribution choice, not authentication.
- No Kinopoisk or broader metadata-source integration yet; that is intentionally deferred.
- Generation currently creates a preliminary draft from the supplied title/URL context. It does not yet perform verified external metadata retrieval, so facts/posters may remain blank until source adapters are added.