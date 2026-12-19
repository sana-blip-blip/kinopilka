"""Disabled Kinopolka local-agent placeholder.

This module deliberately performs no network or model operations. It exists as
a safe starting point for the later Supabase queue worker.
"""

def main() -> None:
    print("Kinopolka local agent is not configured.")
    print("No Ollama model was started and no network requests were made.")
    print("See README.md before enabling a worker.")


if __name__ == "__main__":
    main()
