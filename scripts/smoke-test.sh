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
plugins:
  enabled: [advanced-delegation]
delegation:
  backend: model_map
  backends:
    model_map:
      options:
        - {name: astra, description: Design review, provider: openai-codex, model: gpt-6.2-astra, reasoning_effort: high}
        - {name: terra, description: Visual inspection, provider: openai-codex, model: gpt-6.1-terra, reasoning_effort: medium}
YAML

python - <<'PY'
from pathlib import Path

from agent.delegation_registry import backend_status
from hermes_cli.config import load_config
from hermes_cli.dashboard_auth.registry import get_provider
from hermes_cli.plugins import discover_plugins, get_bundled_plugins_dir

manifest = get_bundled_plugins_dir() / "advanced-delegation" / "plugin.yaml"
assert manifest.is_file() and manifest.resolve().is_relative_to(Path("/opt/hermes")), manifest
assert not (manifest.parent / "dashboard").exists(), "Do not publish the delegation preset API"
assert (manifest.parent / "skills/model-routing/SKILL.md").is_file(), "Routing skill missing"

discover_plugins()
assert get_provider("dex") is not None, "Bundled Dex auth provider did not register"
print("Bundled Dex dashboard auth: OK")

config = load_config()["delegation"]
provider, reason = backend_status(config["backend"])
assert provider is not None and not reason, reason
assert provider.task_parameters(config)["option"]["enum"] == ["astra", "terra"]
for label, model, effort in (("astra", "gpt-6.2-astra", "high"), ("terra", "gpt-6.1-terra", "medium")):
    route = provider.route_task({"option": label}, config)
    assert (route["label"], route["provider"], route["model"], route["reasoning_effort"]) == (
        label, "openai-codex", model, effort
    ), route
assert provider.route_task({}, config) == {}, "Unrouted tasks should inherit the parent"
print("Bundled Advanced Delegation: both model routes and parent fallback resolve offline")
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
