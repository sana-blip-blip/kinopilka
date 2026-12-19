# Kinopolka local metadata agent (foundation)

This folder is a disabled foundation only. It does not start Ollama, download a model, make AI requests, or modify Kinopolka records.

## Intended architecture

GitHub Pages remains the static frontend. The local agent will run on one of the two PCs and poll a dedicated Supabase queue using the existing room capability token. This avoids exposing a local PC or Ollama port to the public internet.

1. Kinopolka enqueues a metadata task containing a user-provided title or URL.
2. The local agent claims a task from Supabase using the room token.
3. A later implementation resolves source data (TMDB for films/series, IGDB for games) and optionally asks a locally installed Ollama model to normalize/compose fields.
4. The agent returns a proposed draft. It must not silently overwrite an existing card; a person reviews and accepts it.

## Why Supabase is still needed

GitHub Pages cannot run a backend process and cannot reach a PC behind NAT. A small queue in the existing Supabase project is the bridge. The local agent makes outbound HTTPS requests only. No router port-forwarding and no public Ollama endpoint are required.

## Current status

- No model is configured or started.
- No Ollama API calls are made.
- No queue tables are created automatically.
- The worker is intentionally not enabled until the queue schema, task lifecycle, and authorization rules are reviewed.
- Never put a Supabase service-role key in the browser or this agent's shared configuration. Use the existing anon/publishable key plus room-token RLS for the queue.

## Planned configuration

The eventual local .env should contain Supabase project URL, publishable/anon key, room ID, 256-bit room token, Ollama URL (loopback only, normally http://127.0.0.1:11434), and model name (only after the user chooses and enables a model).

The worker should bind no inbound network listener. It should poll at a conservative interval, claim jobs atomically, limit input size, reject non-HTTP(S) URLs and return a draft for human approval.