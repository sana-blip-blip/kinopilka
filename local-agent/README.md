# Kinopolka local autofill agent

The local agent is an independent optional component. It supports provider adapters so each participant can choose a model on their own computer: local Ollama or remote GigaChat API.

- Provider credentials stay on that participant's computer in the operating system credential store.
- The agent communicates outward to Supabase over HTTPS; it does not expose a public port or Ollama endpoint.
- Supabase is the queue/relay because GitHub Pages is static hosting and cannot run a backend.
- The agent returns a validated draft for human approval; it does not silently write cards.

Read PLAN.md for architecture decisions, security constraints, implementation phases, and compatibility checks.

## Current implementation

The Phase 1 foundation includes a Python package, configuration validation, and a doctor command. Ollama diagnostics query only the local /api/tags endpoint and do not generate text, download models, or start Ollama.

The GigaChat adapter can save an authorization key to the OS credential store and test API access by listing available models. It does not generate content. TLS verification remains enabled. If the certificate chain is not trusted on Windows, configure GIGACHAT_CA_BUNDLE_FILE with the Russian Trusted Root CA certificate path; never disable TLS verification.

Queue polling, task generation, metadata autofill, and site UI integration are not implemented yet.

## Windows quick start

1. Install Python 3.11 or newer.
2. Open PowerShell in this folder (local-agent).
3. Create and activate a virtual environment:

   ```powershell
   py -3.11 -m venv .venv
   .\.venv\Scripts\Activate.ps1
   ```

4. Install the local package:

   ```powershell
   python -m pip install -e ".[dev]"
   ```

5. Copy .env.example to .env and set KINOPOLKA_PROFILE_ID to A or B.
6. For Ollama, set KINOPOLKA_PROVIDER=ollama and run kinopolka-agent doctor.
7. For GigaChat, set KINOPOLKA_PROVIDER=gigachat, then run kinopolka-agent set-gigachat-key. The key is entered with hidden input and saved in Windows Credential Manager. Run kinopolka-agent doctor to test API access.

Use kinopolka-agent delete-gigachat-key to remove the locally stored credential.

Keep .env private. It is ignored by Git. Never put GigaChat credentials or Supabase secret/service-role keys in the repository, browser storage, or queue.

## GigaChat API note

The current Sber developer documentation specifies https://api.giga.chat as the API base URL and documents an OAuth authorization key exchange. The API access plan and quotas must be checked in the user's GigaChat account before use. The Python SDK may require the Russian Trusted Root CA certificate on Windows.

## Current limitations

- No queue polling, database migration, or site UI integration yet.
- The current A/B profile switcher in the website is a display/attribution choice, not authentication.
- The diagnostic checks connectivity/model availability only. It does not generate text.