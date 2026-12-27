#!/bin/sh
set -eu
cd "$(dirname "$0")/../.."
mkdir -p .build
swiftc shared/Preview.swift -module-cache-path "$PWD/.build/modules" editor/AnalysisCache.swift editor/Project.swift tests/editor/main.swift -o .build/editor-checks
.build/editor-checks "$@"
