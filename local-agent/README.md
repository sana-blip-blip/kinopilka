# Legacy local agent (not required for the website)

> **The current Kinopolka website no longer requires this package. Do not install Python, create a virtual environment, or run this agent for normal browser-based Ollama use.**

The website now talks directly to Ollama from the user's browser. For setup, open the AI autofill settings in Kinopolka and follow the built-in Windows guide, or read [the browser Ollama setup guide](../docs/ollama-browser-setup.md).

This directory is retained temporarily for backwards compatibility and for rooms that still have an older independently configured worker. It is not part of the normal installation flow and is not required by the browser worker.

Important differences from the old agent:
- Browser execution supports Ollama only.
- GigaChat is not called directly from the public browser application because that would require exposing a private API secret to client-side code.
- The browser worker uses the existing Supabase queue migration and existing atomic claim/complete/fail RPC functions.
- The site tab must stay open while jobs are processed.
- SQL migration `supabase/migrations/202612190001_ai_queue.sql` still has to be applied once in the user's Supabase project.

Do not share room tokens, invitation links, or API secrets in issues or pull requests.
