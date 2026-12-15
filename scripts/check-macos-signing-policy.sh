#!/usr/bin/env bash
set -euo pipefail

PRIVILEGED_MODE="${USE_PRIVILEGED_HELPER:-0}"
SIGNING_IDENTITY="${CODE_SIGN_IDENTITY:--}"
SKIP_SIGNING="${SKIP_CODESIGN:-0}"
DANGEROUS_OVERRIDE="${ALLOW_INSECURE_PRIVILEGED_ADHOC_SIGNING:-0}"
CLIENT_REQUIREMENT="${DHCP_HELPER_CLIENT_REQUIREMENT:-}"

if [[ "$PRIVILEGED_MODE" != "1" ]]; then
    exit 0
fi

if [[ "$SIGNING_IDENTITY" != "-" && -n "$SIGNING_IDENTITY" && "$SKIP_SIGNING" != "1" ]]; then
    exit 0
fi

if [[ "$DANGEROUS_OVERRIDE" == "1" ]]; then
    REQUIREMENT_WITHOUT_WHITESPACE="${CLIENT_REQUIREMENT//[[:space:]]/}"
    if [[ -z "$REQUIREMENT_WITHOUT_WHITESPACE" ]]; then
        echo "Refusing privileged ad-hoc helper package without DHCP_HELPER_CLIENT_REQUIREMENT." >&2
        echo "The helper would install but reject every XPC client." >&2
        exit 1
    fi
    echo "WARNING: allowing an ad-hoc privileged helper with an explicit local client requirement." >&2
    exit 0
fi

echo "Refusing privileged helper package without a real signing identity." >&2
echo "Set CODE_SIGN_IDENTITY to a Developer ID identity, or use ALLOW_INSECURE_PRIVILEGED_ADHOC_SIGNING=1 only for isolated development." >&2
exit 1
