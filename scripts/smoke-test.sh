#!/bin/sh
set -eu

mkdir -p "$HERMES_HOME"
gh --version
hermes --version
(
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
unset DISPLAY WAYLAND_DISPLAY
cd "$work"
blender --version
blender --background --factory-startup --disable-autoexec --threads 2 \
  --python-exit-code 1 --python-expr '
import bpy
from pathlib import Path
bpy.ops.mesh.primitive_cube_add(size=1)
bpy.context.object.name = "SmokeGeometry"
bpy.ops.wm.save_as_mainfile(filepath=str(Path("smoke.blend").resolve()))
'
blender --background --factory-startup --disable-autoexec --threads 2 \
  smoke.blend --python-exit-code 1 --python-expr '
from pathlib import Path
import bpy
obj = bpy.data.objects["SmokeGeometry"]
assert len(obj.data.vertices) == 8 and tuple(obj.dimensions) == (1.0, 1.0, 1.0)
scene = bpy.context.scene
scene.render.engine = "CYCLES"
scene.cycles.device = "CPU"
scene.cycles.samples = 1
scene.cycles.use_denoising = False
scene.render.resolution_x = scene.render.resolution_y = 64
scene.render.resolution_percentage = 100
scene.render.image_settings.file_format = "PNG"
scene.render.filepath = str(Path("smoke.png").resolve())
bpy.ops.render.render(write_still=True)
image = bpy.data.images.load(scene.render.filepath)
assert tuple(image.size) == (64, 64)
print("Headless Blender: generated, reopened, and rendered a test scene")
'
export BLENDER_USER_RESOURCES="$work/blender-user"
blender --background --online-mode --command extension install-file \
  /opt/blender-mcp/mcp-1.0.3.zip --repo user_default --enable
python - <<'PY'
import asyncio
import os
import socket
import subprocess

from mcp import ClientSession, StdioServerParameters
from mcp.client.stdio import stdio_client


async def verify():
    with socket.socket() as sock:
        sock.bind(('127.0.0.1', 0))
        port = sock.getsockname()[1]
    env = dict(os.environ, BLENDER_MCP_HOST='127.0.0.1', BLENDER_MCP_PORT=str(port))
    with open('bridge.log', 'w+') as log:
        bridge = subprocess.Popen(
            ['blender', '--background', '--disable-autoexec', '--threads', '2',
             '--online-mode', 'smoke.blend', '--command', 'blender_mcp', '--port', str(port)],
            stdout=log, stderr=subprocess.STDOUT,
        )
        try:
            async with asyncio.timeout(45):
                while True:
                    if bridge.poll() is not None:
                        raise RuntimeError(f'Blender bridge exited: {bridge.returncode}')
                    try:
                        _, writer = await asyncio.open_connection('127.0.0.1', port)
                    except ConnectionRefusedError:
                        await asyncio.sleep(0.2)
                        continue
                    writer.close()
                    await writer.wait_closed()
                    break
                server = StdioServerParameters(command='blender-mcp', args=['--transport', 'stdio'], env=env)
                async with stdio_client(server) as (reader, writer):
                    async with ClientSession(reader, writer) as session:
                        await session.initialize()
                        result = await session.call_tool('get_objects_summary', {})
                        assert not result.is_error and 'SmokeGeometry' in result.model_dump_json(), result
                print('Blender Lab MCP: read test geometry through the loopback bridge')
        except BaseException:
            log.seek(0)
            print(log.read())
            raise
        finally:
            if bridge.poll() is None:
                bridge.terminate()
                try:
                    bridge.wait(timeout=5)
                except subprocess.TimeoutExpired:
                    bridge.kill()
                    bridge.wait()


asyncio.run(verify())
PY
)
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
dex = get_provider("dex")
assert dex is not None, "Bundled Dex auth provider did not register"
claims = {"federated_claims": {"connector_id": "github", "user_id": "123"},
          "email": "allowed@example.invalid", "email_verified": True}
assert dex._access_policy.allows(claims)
assert not dex._access_policy.allows(dict(claims, email_verified=False))
assert not dex._access_policy.allows(dict(claims, federated_claims={"connector_id": "github", "user_id": "999"}))
print("Bundled Dex dashboard auth and fail-closed allowlist: OK")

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

# Verify the exact configuration seams used by the GitOps local inference trial.
python - <<'PY'
from hermes_cli.config import get_custom_provider_context_length
from hermes_cli.model_switch import _load_direct_aliases, direct_alias_runtime_request
from speech.command_provider import (
    _resolve_command_provider_config, _get_command_tts_output_format,
    _is_command_tts_voice_compatible, render_command_template,
)
from subprocess import check_output

url = "http://local-llm.local-llm.svc.cluster.local:8080/v1"
config = {
    "providers": {"local-llm": {"base_url": url, "api_mode": "chat_completions",
        "api_key": "local-no-auth", "models": {"qwen3.8-27b": {"context_length": 65536}}}},
    "model_aliases": {"local-llm": {"provider": "custom", "model": "qwen3.8-27b",
        "base_url": url, "api_key": "local-no-auth"}},
    "tts": {"provider": "local-tts", "providers": {"local-tts": {
        "type": "command", "command": "cat {input_path} > {output_path}",
        "format": "wav", "voice_compatible": True}}},
}
alias = _load_direct_aliases(config)["local-llm"]
assert (alias.model, alias.base_url) == ("qwen3.8-27b", url)
assert direct_alias_runtime_request(alias) == ("custom", "local-no-auth")
assert get_custom_provider_context_length(alias.model, url, config=config) == 65536
tts = _resolve_command_provider_config("local-tts", config["tts"])
assert tts and _get_command_tts_output_format(tts) == "wav"
assert _is_command_tts_voice_compatible(tts)
assert render_command_template(tts["command"], {"input_path": "/tmp/in file", "output_path": "/tmp/out"}) == "cat '/tmp/in file' > /tmp/out"
assert "libopus" in check_output(["ffmpeg", "-hide_banner", "-encoders"], text=True)
print("Local LLM alias/context, command TTS and Opus encoder: OK")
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
