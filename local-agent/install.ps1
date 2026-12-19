$ErrorActionPreference = "Stop"
Set-Location $PSScriptRoot

Write-Host "Kinopolka local agent setup" -ForegroundColor Cyan

$launcher = Get-Command py -ErrorAction SilentlyContinue
if (-not $launcher) {
    throw "Python Launcher (py) was not found. Install Python 3.11+ from python.org and enable the launcher."
}

$pythonVersion = & py -3.11 --version 2>$null
if ($LASTEXITCODE -ne 0) {
    $pythonVersion = & py -3.12 --version 2>$null
    if ($LASTEXITCODE -ne 0) {
        throw "Python 3.11 or 3.12 is required."
    }
    $pythonArgs = @("-3.12")
} else {
    $pythonArgs = @("-3.11")
}

if (-not (Test-Path ".venv")) {
    & py @pythonArgs -m venv .venv
    if ($LASTEXITCODE -ne 0) { throw "Could not create Python virtual environment." }
}

$python = Join-Path $PSScriptRoot ".venv\Scripts\python.exe"
& $python -m pip install --upgrade pip
if ($LASTEXITCODE -ne 0) { throw "Could not upgrade pip." }

& $python -m pip install .
if ($LASTEXITCODE -ne 0) { throw "Could not install Kinopolka local agent." }

if (Test-Path ".\\kinopolka-agent-room.json") {
    & $python -m kinopolka_agent.cli setup --config-file ".\\kinopolka-agent-room.json"
} else {
    & $python -m kinopolka_agent.cli setup
}
if ($LASTEXITCODE -ne 0) { throw "Agent setup did not complete." }

Write-Host ""
Write-Host "Setup finished. Run: .\.venv\Scripts\kinopolka-agent.exe doctor" -ForegroundColor Green
Write-Host "After the queue migration is applied, start: .\.venv\Scripts\kinopolka-agent.exe run-worker"
