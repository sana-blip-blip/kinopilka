# Kinopolka desktop distribution

## Mandatory product rule

A normal Kinopolka user must not install or configure Python, pip, virtual environments, Ollama, llama.cpp, model files, CUDA Toolkit, Git, Node.js, or any other development/runtime package manually.

The user installs one signed Windows application: **Kinopolka**. The app owns its local inference runtime and model lifecycle. The machine contributes compute resources (GPU/CPU, VRAM/RAM and disk); it is not expected to provide a preconfigured AI stack.

This is a release requirement, not an optional convenience.

## Target user experience

1. Download and run one Kinopolka-Setup.exe.
2. The app opens automatically and offers **Connect room**. The user selects the room config downloaded from Kinopolka; no copying into program folders and no editing .env.
3. The app checks available hardware and disk space, then silently provisions the compatible inference backend and model. The UI shows download progress, model size, and an option to pause/cancel. No separate installer or terminal is shown.
4. The app validates the connection, then can be enabled for automatic operation. The queue worker is not enabled until the room queue migration is deployed and the room feature is enabled.
5. The app runs in the notification area and starts with Windows only after the user opts in.

The user should never have to choose a model ID, runtime build, CUDA version, Python version, or local port.

## Runtime architecture

- **Desktop shell:** Windows x64 per-user installer. The application and Python interpreter are bundled into the application build (for example, PyInstaller); Python is not installed system-wide.
- **Inference engine:** app-managed llama.cpp llama-server, downloaded from a pinned, tested official release. Use CUDA for compatible NVIDIA hardware, Vulkan for supported GPU devices, and CPU as a fallback. Bundle the engine's redistributable DLLs with that managed runtime. Do not depend on a separately installed Ollama service.
- **Model:** a versioned model manifest selects a GGUF quantization by available VRAM/RAM and free disk space. Download is automatic, resumable, size-checked and hash-verified. Keep the model license and source visible in the app's About/Diagnostics screen.
- **Provider contract:** retain the existing room-level primary-provider plus ordered-fallback policy. Internally, the local provider talks to the app-managed llama-server OpenAI-compatible endpoint. Do not expose that endpoint to the LAN.
- **Networking:** local inference binds only to 127.0.0.1; Supabase communication remains outbound HTTPS. The model endpoint is not a public service and no router port forwarding is required.
- **Secrets:** store room capability tokens and provider secrets in Windows Credential Manager/DPAPI-backed storage. Do not put secrets in logs, model prompts, crash reports, command-line arguments, or the Git repository.
- **Configuration:** settings and model assets live outside the installation directory, under %LOCALAPPDATA%/Kinopolka. Update/uninstall of program files must not silently erase the user's room link, logs, or downloaded model.
- **Updates:** app checks the Kinopolka GitHub Releases channel, verifies a signed/hashed update package, closes its worker cleanly, updates application files, and restarts. It must leave the user-data directory, credentials and model cache untouched. Failed updates roll back to the previous working app.

## Hardware and first-run behavior

The app detects GPU vendor, supported backend, VRAM, system RAM and free disk space. It picks a conservative compatible quantization and context size. If acceleration is unavailable, the app may offer CPU mode when the machine meets minimum memory requirements; it must not silently download a model that cannot run.

The app must clearly report the minimum resource requirements before a multi-gigabyte download. The user does not install GPU toolkits or inference runtimes. A compatible vendor graphics driver is an ordinary hardware prerequisite; the app must detect a missing/incompatible driver and explain it without asking the user to install development tools.

No model/backend download starts before the app has checked free disk space and the user has seen the required download size. Downloads must be resumable and verified before activation.

## Upgrade and migration rules

- Preserve user settings, room pairing, Credential Manager entries, logs and model files across every application update.
- Store application version separately from configuration schema version.
- Migrate settings automatically and atomically; keep a backup until the new version has passed startup checks.
- Never ask the user to re-enter room tokens or re-download a valid model because the application code changed.
- A model update is a separate, controlled operation; do not redownload a model on every app update.
- Keep a rollback path if update or configuration migration fails.

## Development mode

The existing Python CLI remains available for contributors and CI. It is a developer workflow only and must not be presented as the normal end-user installation path.

## Release acceptance criteria

- A clean Windows 10/11 x64 VM with no Python, Ollama, CUDA Toolkit, Git or Node.js installed can install and launch Kinopolka.
- The installer does not require administrator rights for per-user installation.
- First-run setup pairs a room without PowerShell, environment-file editing, or file copying into application folders.
- Runtime and model are provisioned by the app with visible progress, free-space checks, resumable downloads and SHA-256 verification.
- NVIDIA CUDA, Vulkan and CPU fallback paths are tested on representative hardware.
- The local model endpoint listens on loopback only.
- The app can restart Windows and resume its worker/model setup without losing state.
- Updating from an older app version preserves pairing, credentials and the already-downloaded model.
- A failed update rolls back without corrupting user data.
- Automated tests cover path migration, download verification, runtime lifecycle, updater preservation and failure recovery.
