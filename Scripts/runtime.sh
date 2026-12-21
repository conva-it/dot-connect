# Source from build.sh / check.sh. All generated files stay outside the checkout.
if [[ "$(uname -sm)" != 'Darwin arm64' ]]; then
    echo 'Build on an Apple Silicon Mac with a native arm64 shell.' >&2
    exit 1
fi
if [[ -z "${DOT_TEST_PYTHON:-}" ]]; then
    export UV_CACHE_DIR="$cache/uv-cache"
    uv venv --quiet --python 3.12 "$work/runtime"
    export DOT_TEST_PYTHON="$work/runtime/bin/python"
    uv pip install --quiet --only-binary=:all: --require-hashes \
        --python "$DOT_TEST_PYTHON" -r Scripts/requirements-build.txt
fi
