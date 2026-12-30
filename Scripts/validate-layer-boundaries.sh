#!/bin/bash

set -euo pipefail

ROOT_DIR="$(cd "$(dirname "$0")/.." && pwd)"
DOMAIN_SOURCES="${ROOT_DIR}/Packages/LocalCutCore/Sources/LocalCutDomain"
APPLE_CORE_SOURCES="${ROOT_DIR}/Packages/LocalCutCore/Sources/LocalCutCore"
PLATFORM_SOURCES="${ROOT_DIR}/Packages/LocalCutCore/Sources/LocalCutPlatform"
APP_SOURCES="${ROOT_DIR}/LocalCut Studio"

# Prints offending lines and succeeds when a pattern matches. grep exits 2 when
# it cannot search at all; treat that as a failure, never as "no violations".
found() {
    local pattern="$1"
    shift
    local status=0
    grep -rnE --include='*.swift' -- "${pattern}" "$@" || status=$?
    if [ "${status}" -gt 1 ]; then
        echo "ERROR: could not search: $*" >&2
        exit "${status}"
    fi
    return "${status}"
}

# Builds a pattern that matches any spelling of `import <module>`, including
# attributes, access levels, submodules, and trailing comments.
imports() {
    echo "^[[:space:]]*(@[A-Za-z_]+(\([^)]*\))?[[:space:]]+)*((public|package|internal|fileprivate|private)[[:space:]]+)?import[[:space:]]+((class|enum|func|let|protocol|struct|typealias|var)[[:space:]]+)?($1)([^A-Za-z0-9_]|\$)"
}

domain_forbidden_imports=$(imports "SwiftUI|AppKit|AVKit|AVFoundation|CoreMedia|CoreGraphics|CoreVideo|VideoToolbox|Accelerate|Metal|MetalKit|ScreenCaptureKit|Observation|WebRTC|Lottie|os")
if found "${domain_forbidden_imports}" "${DOMAIN_SOURCES}"; then
    echo "ERROR: LocalCutDomain must remain Foundation-only and cross-platform."
    exit 1
fi

if found "$(imports LocalCutCore)" "${DOMAIN_SOURCES}"; then
    echo "ERROR: LocalCutDomain must not depend on the Apple media core."
    exit 1
fi

if found "$(imports LocalCutPlatform)" "${DOMAIN_SOURCES}" "${APPLE_CORE_SOURCES}"; then
    echo "ERROR: lower layers must not depend on the macOS platform layer."
    exit 1
fi

apple_core_forbidden_imports=$(imports "SwiftUI|AppKit|AVKit|AVFoundation|ScreenCaptureKit|WebRTC|Lottie")
if found "${apple_core_forbidden_imports}" "${APPLE_CORE_SOURCES}"; then
    echo "ERROR: LocalCutCore must not import UI, AVFoundation, or app-layer dependencies."
    exit 1
fi

platform_forbidden_imports=$(imports "SwiftUI|Charts|AppIntents")
if found "${platform_forbidden_imports}" "${PLATFORM_SOURCES}"; then
    echo "ERROR: LocalCutPlatform must remain presentation-independent."
    exit 1
fi

if found '(^|[^A-Za-z0-9_])LocalCut_Studio([^A-Za-z0-9_]|$)' \
    "${DOMAIN_SOURCES}" "${APPLE_CORE_SOURCES}" "${PLATFORM_SOURCES}"; then
    echo "ERROR: package targets must not depend on the macOS app module."
    exit 1
fi

if found "$(imports "WebRTC|ScreenCaptureKit|Lottie")" "${APP_SOURCES}"; then
    echo "ERROR: reusable WebRTC, ScreenCaptureKit, and Lottie integration belongs in LocalCutPlatform."
    exit 1
fi

echo "LocalCutDomain, LocalCutCore, and LocalCutPlatform layer boundaries validated."
