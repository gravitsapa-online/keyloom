#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
./package.sh dev
exec open outputs/Keyloom\ Dev.app
