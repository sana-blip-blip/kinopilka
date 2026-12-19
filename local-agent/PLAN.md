# Kinopolka: independent autofill agent — implementation plan

## Goal

Add optional metadata autofill without making GitHub Pages host a backend and without binding the feature to one AI vendor. Each person can choose a provider for their own profile/device: a local Ollama model or a remote provider such as GigaChat. The site remains a static frontend.

## Architecture decisions

1. **Independent local agent.** A small Python process runs on each person's PC. It initiates outbound HTTPS requests; it opens no public listener and does not expose Ollama to the network.
2. **Provider adapters.** A common interface accepts a bounded metadata task and returns a validated draft. Initial providers: Ollama (local) and GigaChat API (remote). New providers can be added without changing the queue protocol.
3. **Per-person settings.** The site stores a preferred provider/model per profile on that browser. Each local agent is configured for one local profile and only processes tasks addressed to that profile and a provider it supports. Profile A/B in the current app are labels/switches, not authenticated identities; this is convenience routing, not a security boundary.
4. **Secrets stay local.** GigaChat credentials are stored in the operating system credential store (Windows Credential Manager via Python keyring), not in GitHub, browser localStorage, or Supabase. Supabase publishable/anon key and room capability token are also local agent configuration, never a service-role/secret key.
5. **Supabase is the relay.** GitHub Pages cannot run a worker or reach a PC behind NAT. The existing Supabase project stores a small task queue and drafts. If a matching agent is offline, its task remains queued.
6. **Sources are separate from LLMs.** The model structures/normalizes data; factual metadata should come from source adapters where possible (TMDB for films/series, IGDB for games). Model output is untrusted and validated. Unknown facts stay blank rather than being invented.
7. **Human approval.** The agent returns a draft. It never silently overwrites or publishes a card; a user reviews and accepts it.

## User experience

- In the room menu, each profile can select Ollama, GigaChat, or later providers.
- Model choice and API credentials are device-local. The other participant never receives or sees the credential.
- The add-card flow accepts a title or URL and creates a task tagged with requester profile, provider, optional model, and entity type.
- The site shows queued / processing / draft ready / failed states.
- A draft can be reviewed and then added to the shared library.
- Setup should be a one-time guided step: install/start agent, choose provider, paste GigaChat key if applicable, test connection. Local model download is an explicit action because model size and hardware requirements vary.

## Security and privacy constraints

- Never put GigaChat keys, Supabase secret/service-role keys, or OAuth access tokens in frontend code, GitHub, task rows, logs, or invite URLs.
- Store GigaChat key in OS credential storage. OAuth access tokens are short-lived and kept in memory only.
- Ollama binds to loopback only (127.0.0.1:11434); no router port forwarding.
- Treat title/URL, fetched pages, and model output as untrusted input. Limit sizes, validate HTTP(S) URLs, block loopback/private/link-local destinations in any URL fetcher, and avoid arbitrary tool execution.
- Validate the resulting draft against the app's existing item/category/status schema and HTML-escape on display.
- Queue policies must be explicitly tested with RLS. Do not use a Supabase secret/service-role key in the agent.
- Current room profile switcher is not authentication. It must not be presented as a secure identity boundary. Strong per-person isolation would require Supabase Auth or separate per-person capabilities before public/multi-user use.

## Phases and acceptance criteria

### Phase 0 — design and compatibility review (this document)
- Check current app profile model, cloud sync, and current SQL/RLS.
- Confirm that GitHub Pages + Supabase relay + outbound-only local agents is compatible.
- Document gaps and no-go conditions.

### Phase 1 — agent foundation (started)
- Create an installable Python package with config validation, structured logging with secret redaction, provider interface, and doctor command.
- Add Ollama health/model discovery without generating content by default. Implemented as a local `/api/tags` diagnostic.
- Add Windows-friendly setup instructions and a .env.example; exclude real .env and local state from Git.
- Add tests for configuration, provider selection, URL validation, and draft schema.
- Keep queue polling disabled until its database migration and RLS tests exist.

### Phase 2 — provider adapters
- Implement Ollama chat with structured JSON output and bounded timeout.
- Add GigaChat adapter using the official Python SDK, current API base URL, OAuth authorization key, and OS credential storage. Keep TLS verification enabled; configure the official Russian Trusted Root CA if the Windows trust chain requires it. This adapter is implemented for connection/model-list diagnostics only; chat generation is not enabled yet.
- Add a connection test for each provider. No silent fallback to a different provider.

### Phase 3 — queue protocol and database
- Design idempotent jobs, leases/atomic claims, retry limits, expiry, status transitions, and result payload limits.
- Add SQL migration plus RLS tests. Keep the existing room table and unrelated policies intact.
- Ensure an agent only processes its configured profile/provider jobs. Document the limitation that current profile labels are not authentication.

### Phase 4 — site integration
- Add per-profile provider/model selection and connection status in the user menu.
- Add title/URL-to-task UI, progress, cancellation, and draft review.
- Never send provider credentials from the browser to Supabase.
- Preserve manual card creation and existing sync when no agent is online.

### Phase 5 — release and verification
- Test two independent agents in one room, different providers, offline/online transitions, duplicate submissions, malformed provider output, and key rotation.
- Run static checks and SQL/RLS tests before merging.
- Deploy to GitHub Pages only after the user approves the PR.

## Compatibility check against the project request

- GitHub Pages remains the only web host: **compatible**. It serves static files only.
- No new paid hosting: **compatible**, using the existing Supabase project as the queue/relay. Supabase quotas still apply.
- One participant local, the other GigaChat: **compatible**, because provider credentials and execution live on each participant's PC.
- Paste a key once and have setup automated: **mostly compatible**. The agent can store the key in Windows Credential Manager and test it. Ollama/model installation and large model downloads require explicit confirmation and disk/RAM/VRAM checks.
- No neural network enabled yet: **compatible**. This branch contains design and inactive scaffolding only; it does not download/start/call a model.
- Important limitation: the current A/B profile switcher is not login/authentication. The first private two-person version can use it for convenience, but it is not safe identity proof against a malicious room member.

## Decisions intentionally deferred

- Exact default Ollama model and quantization (depends on which PC runs it and available RAM/VRAM).
- GigaChat API plan/scope and possible usage charges/limits. Current Sber docs say the target API URL is https://api.giga.chat; new token packages after 1 Nov 2026 are unavailable in the legacy package flow and point users to cloud.ru, so availability/pricing must be checked before depending on it.
- Whether each participant will run their own agent continuously or start it on demand.
- Final queue schema and RLS policy SQL until the existing live Supabase schema/policies are inspected.

## External implementation references

- GigaChat API authorization and current base URL: https://developers.sber.ru/docs/ru/gigachat/api/reference/rest/gigachat-api
- GigaChat Python SDK and TLS certificate guidance: https://developers.sber.ru/docs/ru/gigachat/guides/using-sdks
- Ollama HTTP API: https://github.com/ollama/ollama/blob/main/docs/api.md
- Supabase RLS and grants: https://supabase.com/docs/guides/database/postgres/row-level-security
