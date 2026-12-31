#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
mkdir -p .build/ocr-engine
case "${1:-}" in
    "") main=Scripts/EngineComparison/Compare.swift; output=.build/ocr-engine/compare-engine ;;
    --test) main=Scripts/test_engine_comparison.swift; output=.build/ocr-engine/test-comparison ;;
    *) echo "Usage: $0 [--test]" >&2; exit 2 ;;
esac
swiftc -O -parse-as-library -swift-version 6 -module-cache-path "$PWD/.build/ocr-engine/modules" \
    AozoraOCR/Models/*.swift AozoraOCR/Services/ImageProcessing/*.swift \
    AozoraOCR/Services/OCR/*.swift AozoraOCR/Services/Runtime/*.swift \
    AozoraOCR/Services/Export/*.swift AozoraOCR/Persistence/ProjectStore.swift \
    Scripts/EngineComparison/{Backends,BookTrial,CorpusInspection,Measurement,PreparationTrial,QualityAudit,Trial}.swift "$main" -lsqlite3 -o "$output"
if [[ "${1:-}" == --test ]]; then "$output"; fi
