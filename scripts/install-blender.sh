#!/bin/sh
set -eu

work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
case "$1" in
  amd64)
    version=5.3.0
    archive="blender-$version-linux-x64.tar.xz"
    curl -fsSL --retry 3 "https://download.blender.org/release/Blender5.3/$archive" -o "$work/$archive"
    printf '%s  %s\n' dacb8264197a3f7fda6001285a5a506fc97ee943881261c2c3bd63c882f22e05 "$work/$archive" | sha256sum -c -
    mkdir -p /opt/blender
    tar -xJf "$work/$archive" -C /opt/blender --strip-components=1
    ln -s /opt/blender/blender /usr/local/bin/blender
    uv_arch=x86_64
    uv_sha=f5721ccf97321af0b405ca7d615a830a332848e3dfb293bcd93e95c829ab37a9
    ;;
  arm64)
    # Blender.org does not distribute a Linux ARM64 5.3 binary. Temporarily
    # enable Debian testing for the pinned 5.2 package and its dependencies.
    source_list=/etc/apt/sources.list.d/blender-forky.list
    trap 'rm -rf "$work"; rm -f "$source_list"' EXIT
    printf '%s\n' 'deb [signed-by=/usr/share/keyrings/debian-archive-keyring.gpg] https://deb.debian.org/debian forky main' > "$source_list"
    apt-get -o Acquire::Retries=3 update
    apt-get -o Acquire::Retries=3 install -y --no-install-recommends --no-remove \
      -t forky 'blender=5.2.3+dfsg-1+b1' python3.14
    rm -f "$source_list"
    rm -rf /var/lib/apt/lists/*
    # Debian Blender embeds Debian Python, not Hermes's /usr/local Python.
    cat > /usr/local/bin/blender <<'EOF'
#!/bin/sh
unset PYTHONPATH
unset PYTHONHOME
export BLENDER_SYSTEM_PYTHON=/usr
export PATH="/usr/bin:$PATH"
exec /usr/bin/blender "$@"
EOF
    chmod 0755 /usr/local/bin/blender
    blender --background --factory-startup --python-exit-code 1 \
      --python-expr 'import _multiprocessing, sys; assert sys.prefix == "/usr", sys.prefix'
    uv_arch=aarch64
    uv_sha=0fde2c32458c8679c6abfd391a99a3c313527d777859ac2331aa9882bff0aa9e
    ;;
  *) echo "Unsupported architecture: $1" >&2; exit 1 ;;
esac

blender --version
uv_version=0.13.13
uv_archive="uv-$uv_arch-unknown-linux-gnu"
curl -fsSL --retry 3 "https://github.com/astral-sh/uv/releases/download/$uv_version/$uv_archive.tar.gz" -o "$work/uv.tar.gz"
printf '%s  %s\n' "$uv_sha" "$work/uv.tar.gz" | sha256sum -c -
tar -xzf "$work/uv.tar.gz" -C "$work" "$uv_archive/uv"
uv="$work/$uv_archive/uv"
export UV_CACHE_DIR="$work/uv-cache"
"$uv" venv --python /usr/local/bin/python3 /opt/blender-mcp/venv
cp -r /mnt/blender-lab/mcp "$work/mcp"
"$uv" pip install --python /opt/blender-mcp/venv/bin/python "$work/mcp"
ln -s /opt/blender-mcp/venv/bin/blender-mcp /usr/local/bin/blender-mcp

HOME="$work" blender --background --factory-startup --command extension build \
  --source-dir=/mnt/blender-lab/addon/blender_mcp_addon --output-dir="$work"
install -m 0644 "$work/mcp-1.0.3.zip" /opt/blender-mcp/mcp-1.0.3.zip