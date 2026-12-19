# Kinopolka local autofill agent

The local agent is an independent optional component. It will support multiple AI providers through adapters, initially local Ollama and remote GigaChat API.

- Each participant can choose a provider for their own profile.
- Provider credentials stay on that participant's computer, preferably in Windows Credential Manager.
- The agent communicates outward to Supabase over HTTPS; it does not expose a public port or Ollama endpoint.
- Supabase is the queue/relay because GitHub Pages is static hosting and cannot run a backend.
- The agent returns a validated draft for human approval; it does not silently write cards.

Read PLAN.md before implementation. The plan records architecture decisions, security constraints, phases, acceptance criteria, and compatibility checks.

## Current status

This branch contains planning only. No model is downloaded, started, or called. No GigaChat request is made. Queue polling is not implemented and no database migration is included yet.

The current A/B profile switcher in the website is a display/attribution choice, not authentication. Do not treat it as a security boundary.