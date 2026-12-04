#!/bin/sh
set -eu

mkdir -p "$HERMES_HOME"
gh --version
hermes --version
python - <<'PY'
from ctypes.util import find_library
import edge_tts
import discord.opus
import ctranslate2
import onnxruntime
from faster_whisper import WhisperModel

library = find_library("opus")
assert library, "Opus was not found by ctypes"
discord.opus.load_opus(library)
assert discord.opus.is_loaded()
discord.opus.Decoder()
compute_types = ctranslate2.get_supported_compute_types("cpu")
assert compute_types, "No CTranslate2 CPU compute types are available"
print("Edge TTS, Whisper STT imports and Opus decoder: OK")
print("CTranslate2 CPU compute types:", sorted(compute_types))
PY

cat > "$HERMES_HOME/config.yaml" <<'YAML'
dashboard:
  oauth:
    dex:
      issuer: https://dex.example.invalid
      client_id: hermes-dashboard
      access:
        users:
          - connector_id: github
            user_id: "123"
YAML

python - <<'PY'
from hermes_cli.dashboard_auth.registry import get_provider
from hermes_cli.plugins import discover_plugins

discover_plugins()
assert get_provider("dex") is not None, "Bundled Dex auth provider did not register"
print("Bundled Dex dashboard auth: OK")
PY

# CI bypasses the container entrypoint; give the runtime user a private XDG directory.
export XDG_RUNTIME_DIR="$(mktemp -d)"
trap 'hermes computer-use screen stop || true; rm -rf "$XDG_RUNTIME_DIR"' EXIT
python - <<'PY'
from pathlib import Path
from pm import installed_package
from tools.computer_use.cua_backend_driver import resolve_cua_driver_cmd

driver = installed_package("cua-driver")
assert driver and driver.binary, "PM did not find cua-driver"
assert driver.binary.resolve().is_relative_to(Path("/opt/hermes/tools"))
assert resolve_cua_driver_cmd() == str(driver.binary), "Hermes did not select the PM driver"
print(f"Image-owned PM driver: OK ({driver.binary})")
PY
hermes computer-use status
hermes computer-use screen start
python - <<'PY'
from pathlib import Path
from bots.desktop.runtime import status

screen = status()
assert screen.running and screen.display, "Bot Screen did not start"
assert screen.socket and Path(screen.socket).is_socket(), "No Bot Screen RFB socket"
print(f"Bot Screen and private RFB socket: OK ({screen.display})")
PY
