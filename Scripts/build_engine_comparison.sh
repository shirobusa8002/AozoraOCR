#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/ocr-engine
swiftc -O -parse-as-library -swift-version 6 -module-cache-path "$PWD/.build/ocr-engine/modules" \
    AozoraOCR/Models/*.swift AozoraOCR/Services/ImageProcessing/*.swift \
    AozoraOCR/Services/OCR/*.swift AozoraOCR/Services/Runtime/*.swift \
    AozoraOCR/Services/Export/*.swift AozoraOCR/Persistence/ProjectStore.swift \
    Scripts/EngineComparison/*.swift -lsqlite3 -o .build/ocr-engine/compare-engine
