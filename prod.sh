#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
exec ./package.sh prod
