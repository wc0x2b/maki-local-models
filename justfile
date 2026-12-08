default: quick-test

# Maki runs plugins on LuaJIT, so the tests do too.
quick-test:
    #!/bin/sh
    set -e
    for spec in tests/*_spec.lua; do
        luajit "$spec"
    done

# Copies the package into the maki package directory, for a test in maki.
install-local:
    #!/bin/sh
    set -e
    dest="${XDG_DATA_HOME:-$HOME/.local/share}/maki/site/pack/wc0x2b/start/maki-local-models"
    mkdir -p "$dest"
    cp -r plugin.toml plugin lua "$dest/"
    echo "Installed to $dest"
