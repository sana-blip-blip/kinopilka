# Architecture notice

> Superseded for normal use: the website now processes Ollama jobs directly in the browser. The Python agent described below is legacy-only and is not required by users. See [the browser Ollama setup guide](../docs/ollama-browser-setup.md).

# Kinopolka: independent autofill agent — implementation plan

## Goal

Add optional metadata autofill without making GitHub Pages host a backend or binding the feature to one AI vendor. The room has exactly one active primary AI provider and an ordered list of optional fallback providers. A local agent on either participant's PC can serve only providers it has configured and credentials for.

## Architecture decisions

1. **Independent local agent.** A small Python process runs on each person's PC. It initiates outbound HTTPS requests; it opens no public listener and does not expose Ollama to the network.
2. **Provider adapters.** A common interface accepts a bounded metadata task and returns a validated draft. Initial providers: Ollama (local) and GigaChat API (remote). New providers can be added without changing the queue protocol.
3. **One room-wide provider policy.** Room settings contain exactly one `primary_provider` and an ordered `fallback_providers` array. The primary cannot appear in fallbacks; fallback entries must be unique. This is a room setting, not a per-profile setting. The intended UI is a dropdown for the primary and a multi-select dropdown for fallbacks.
4. **Agents advertise capabilities, not priority.** Each agent is configured with the provider adapters it can serve on that computer. It only claims jobs matching one of those providers. For example, the room can choose GigaChat as primary and Ollama as fallback; a GigaChat-capable agent and an Ollama-capable agent can run on separate PCs.
5. **Secrets stay local.** GigaChat credentials are stored in the operating system credential store (Windows Credential Manager via Python keyring), not in GitHub, browser localStorage, or Supabase. Supabase publishable/anon key and room capability token are local agent configuration, never a service-role/secret key.
6. **Supabase is the relay.** GitHub Pages cannot run a worker or reach a PC behind NAT. The existing Supabase project stores a small task queue and drafts. If a matching agent is offline, its task remains queued.
7. **Fallback is explicit and bounded.** The queue coordinator advances to the next provider only after a retryable failure or timeout of the current provider, records the attempted provider, and enforces a maximum attempt count. It must not silently switch providers for privacy/cost reasons; the user sees which provider handled the draft.
8. **Sources are separate from LLMs.** The model structures/normalizes data; factual metadata should come from source adapters where possible. Kinopoisk and broader metadata enrichment are deliberately deferred. Model output is untrusted and validated. Unknown facts stay blank rather than being invented.
9. **Human approval.** The agent returns a draft. It never silently overwrites or publishes a card; a user reviews and accepts it.

## User experience

- In room settings, choose exactly one active provider from a dropdown.
- Choose zero or more fallback providers from a multi-select dropdown; order defines priority.
- The room's provider policy applies to both participants and all autofill tasks.
- Each local agent has its own enabled-provider capabilities and local credentials. A user can configure Ollama, GigaChat, or both on their own computer.
- The add-card flow accepts a title or URL and creates a task tagged with the room provider policy snapshot and entity type.
- The site shows queued / processing / draft ready / failed states and identifies which provider completed the task.
- A draft can be reviewed and then added to the shared library.
- Setup should be a one-time guided step: install/start agent, select locally available providers, paste GigaChat key if applicable, test connection. Local model download is an explicit action because model size and hardware requirements vary.

## Security and privacy constraints

- Never put GigaChat keys, Supabase secret/service-role keys, or OAuth access tokens in frontend code, GitHub, task rows, logs, or invite URLs.
- Store GigaChat key in OS credential storage. OAuth access tokens are short-lived and kept in memory only.
- Ollama binds to loopback only (127.0.0.1:11434); no router port forwarding.
- Treat title/URL, fetched pages, and model output as untrusted input. Limit sizes, validate HTTP(S) URLs, block loopback/private/link-local destinations in any URL fetcher, and avoid arbitrary tool execution.
- Validate the resulting draft against the app's existing item/category/status schema and HTML-escape on display.
- Queue policies must be explicitly tested with RLS. Do not use a Supabase secret/service-role key in the agent.
- Current profile A/B switcher is not authentication. It must not be presented as a secure identity boundary. Strong per-person isolation requires Supabase Auth or separate per-person capabilities before public/multi-user use.

## Phases and acceptance criteria

### Phase 0 — design and compatibility review
- Confirm GitHub Pages + Supabase relay + outbound-only local agents is compatible.
- Record the one-primary-plus-ordered-fallbacks room policy and the security limitations of current profile labels.

### Phase 1 — agent foundation (started)
- Installable Python package with config validation and provider interface.
- Ollama local health/model discovery without generating content by default.
- Shared metadata request/draft contracts with strict field allowlist, length limits, category allowlist, and public HTTPS URL validation.
- GigaChat credential storage and API connectivity/model-list diagnostic with TLS verification.
- Each agent can enable one or more local provider adapters; the room's primary/fallback policy is separate.
- Add automated tests and GitHub Actions for configuration, provider policy, request/draft validation, and generation pipeline.

### Phase 2 — provider generation
- Implement Ollama chat with structured JSON output and bounded timeout. Implemented using local `/api/chat` JSON mode.
- Implement GigaChat structured generation using the official SDK; keep TLS verification enabled. Implemented as a JSON-response adapter.
- Add a common provider result/error contract. Never fallback on invalid room policy or user cancellation. Shared generation pipeline and draft validation are implemented.

### Phase 3 — queue protocol and database
- Design idempotent jobs, leases/atomic claims, retry limits, expiry, provider attempt history, status transitions, and result payload limits. Additive SQL schema/RPCs, Python state model, outbound Supabase REST client, and polling worker are implemented in PR #3; live database deployment and site enqueue integration remain.
- Add SQL migration plus RLS tests. Keep the existing room table and unrelated policies intact. Migration and PostgreSQL smoke test are prepared in PR #3. CI exposed and fixed a NOT NULL lease/deadline conflict; rerun CI before considering this phase verified. No live migration has been applied.
- Enforce one active provider plus ordered fallbacks at the database/task coordinator boundary.
- Ensure agents only process provider jobs they advertise. Current profile labels are not authentication.

### Phase 4 — site integration
- Add room-level primary-provider dropdown and fallback multi-select in the room sync/settings modal. Implemented for current providers (one fallback is possible while only two providers exist).
- Add title-to-task UI, queue status refresh, and draft preview/acceptance into the local library. Implemented; source URL input and cancellation remain deferred.
- Never send provider credentials from the browser to Supabase. Implemented: only room token and public Supabase key are used by the browser.
- Preserve manual card creation and existing sync when no agent is online. Manual creation remains unchanged.

### Phase 5 — release and verification
- Test two agents in one room, different provider capabilities, primary failure/fallback order, offline/online transitions, duplicate submissions, malformed provider output, and key rotation.
- Run Python tests, Node syntax validation, and SQL/RLS tests before merging. CI workflow covers these checks.
- Deploy to GitHub Pages only after the user approves the PR.

## Compatibility check

- GitHub Pages remains the only web host: **compatible**; it serves static files only.
- No new paid hosting: **compatible**, using the existing Supabase project as queue/relay. Supabase quotas still apply.
- Room has one primary and optional backups: **compatible**; policy module validates exactly one primary and unique ordered fallbacks.
- One participant local, the other GigaChat: **compatible**; separate agents advertise different capabilities and keep their own credentials.
- Paste a key once: **partially automated**; GigaChat key can be stored in Windows Credential Manager. Ollama/model download requires explicit user confirmation and hardware/disk checks.
- Provider generation adapters are implemented locally; they remain opt-in and are not started automatically. The queue client, worker, room policy UI, enqueue flow, queue status, and draft acceptance are implemented in PR #3.
- Queue worker now polls via outbound HTTPS and only claims jobs for locally enabled providers; it reads category keys from the shared room data and returns validated drafts. The site can configure room policy and enqueue tasks. The worker must not be started against the live room until the SQL migration is applied.
- Important limitation: current A/B profile switcher is not login/authentication and cannot safely enforce identity-level authorization.

## Decisions deferred

- Exact default Ollama model and quantization (depends on each PC's RAM/VRAM).
- GigaChat API plan/scope and possible usage charges/limits.
- Applying the queue migration to the live Supabase project until its current schema and RLS policies are inspected.
- Kinopoisk and other metadata source adapters, explicitly after the agent/queue foundation.