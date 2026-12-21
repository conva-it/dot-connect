#!/bin/bash
set -euo pipefail
export PYINSTALLER_CONFIG_DIR="$PWD/freeze-cache"
python="${DOT_TEST_PYTHON:?Set DOT_TEST_PYTHON to the private build environment}"
"$python" -IB -m PyInstaller --onedir --name DotMCP --log-level ERROR --noconfirm \
  --copy-metadata mcp --collect-data jsonschema_specifications \
  --hidden-import uvicorn.protocols.http.h11_impl --hidden-import uvicorn.lifespan.on \
  --hidden-import uvicorn.loops.asyncio --exclude-module tkinter \
  Gateway/local.py
# Never require a live account for install or release validation.
printf '{"mode":"check"}' | env -i HOME="$PWD" LANG=en_US.UTF-8 PATH=/usr/bin:/bin dist/DotMCP/DotMCP | \
  "$python" -IB -c 'import json,sys;r=json.load(sys.stdin);assert len(r["tools"])==11 and r["sources"]==3 and not r["lines"];print("Embedded MCP OK")'
