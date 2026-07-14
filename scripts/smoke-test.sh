#!/usr/bin/env bash
#
# Proves the image actually serves WebSockets before it is allowed anywhere
# near a user. "The container started" is a weaker claim than it sounds:
# Reverb can boot, bind its port, and still refuse every handshake because the
# apps array never reached it. So this drives the Pusher protocol for real.
#
#   1. Reverb answers HTTP at all
#   2. the HEALTHCHECK baked into the image goes healthy
#   3. a key that IS in HUBDEV_REVERB_APPS gets pusher:connection_established
#   4. a key that is NOT in it does not
#
# Usage: scripts/smoke-test.sh [image]     (default: hubdev-reverb:dev)

set -uo pipefail

IMAGE="${1:-hubdev-reverb:dev}"
PORT="${PORT:-18099}"
NAME="hubdev-reverb-smoke-$$"

# The same shape Go's json.Marshal([]reverb.AppEntry) produces. `site` and
# `created_at` ride along and the config must ignore them — that is part of
# what this asserts.
APPS='[{"site":"smoke","app_id":"smoke-app","key":"smoke-key","secret":"smoke-secret","allowed_origins":["*"],"created_at":"2026-01-01T00:00:00Z"}]'

FAILED=0
pass() { printf '  \033[32mok\033[0m    %s\n' "$1"; }
fail() { printf '  \033[31mFAIL\033[0m  %s\n' "$1"; FAILED=1; }

dump() {
    echo "  --- container logs ---"
    docker logs "$NAME" 2>&1 | tail -25 | sed 's/^/      /'
}

cleanup() { docker rm -f "$NAME" >/dev/null 2>&1 || true; }
trap cleanup EXIT

echo "==> starting $IMAGE on 127.0.0.1:$PORT"
if ! docker run -d --name "$NAME" \
        -e HUBDEV_REVERB_APPS="$APPS" \
        -p "127.0.0.1:${PORT}:8080" \
        "$IMAGE" >/dev/null; then
    echo "could not start the container"
    exit 1
fi

# Readiness has to be answered by Reverb, not by Docker. Probing the TCP port
# is a trap: docker-proxy binds the host port the moment the container starts,
# so the port accepts connections while the process inside is still booting and
# the test races ahead into an empty socket. An HTTP status code can only come
# from Reverb. (It is a 404 — there is no route for /, and that is fine: any
# real response proves the server is up.)
echo "==> waiting for Reverb to answer HTTP"
ready=0
for _ in $(seq 1 60); do
    code="$(curl -s -o /dev/null -w '%{http_code}' --max-time 2 "http://127.0.0.1:${PORT}/" || true)"
    if [ "$code" != "000" ] && [ -n "$code" ]; then
        ready=1
        break
    fi
    sleep 0.5
done

if [ "$ready" -ne 1 ]; then
    fail "Reverb never answered HTTP"
    dump
    exit 1
fi
pass "Reverb is answering HTTP"

# The image ships a HEALTHCHECK; HubDev may key its status off it, so a broken
# one should fail the build rather than surface later as a service that never
# leaves "starting".
echo "==> waiting for the image HEALTHCHECK"
healthy=0
for _ in $(seq 1 60); do
    state="$(docker inspect --format '{{.State.Health.Status}}' "$NAME" 2>/dev/null || true)"
    if [ "$state" = "healthy" ]; then
        healthy=1
        break
    fi
    [ "$state" = "unhealthy" ] && break
    sleep 1
done
if [ "$healthy" -eq 1 ]; then
    pass "HEALTHCHECK reports healthy"
else
    fail "HEALTHCHECK never went healthy (last state: ${state:-unknown})"
fi

# A real Pusher handshake. Reverb serves the socket at /app/<key> and sends
# pusher:connection_established immediately after the upgrade. curl streams the
# raw frames; the payload is plain text inside them, so grep -a reads it.
# curl exits 28 on --max-time, which is expected — the socket stays open by
# design — so the exit code is ignored and only the bytes are judged.
handshake() {
    local key="$1"
    curl -s -N -i --max-time 6 --http1.1 \
        -H "Connection: Upgrade" \
        -H "Upgrade: websocket" \
        -H "Sec-WebSocket-Version: 13" \
        -H "Sec-WebSocket-Key: $(head -c 16 /dev/urandom | base64)" \
        "http://127.0.0.1:${PORT}/app/${key}?protocol=7&client=smoke&version=1.0" 2>/dev/null
    return 0
}

echo "==> handshake with a key that IS in HUBDEV_REVERB_APPS"
good="$(handshake smoke-key)"

if grep -qa "101 Switching Protocols" <<<"$good"; then
    pass "upgraded to websocket"
else
    fail "no 101 upgrade"
fi

if grep -qa "pusher:connection_established" <<<"$good"; then
    pass "the app from HUBDEV_REVERB_APPS accepted the connection"
else
    fail "no pusher:connection_established — the apps array did not reach Reverb"
    echo "  --- response (${#good} bytes) ---"
    printf '%s\n' "$good" | head -20 | sed 's/^/      /'
    dump
fi

echo "==> handshake with a key that is NOT in HUBDEV_REVERB_APPS"
bad="$(handshake not-a-real-key)"

# Asserting the invariant — an unknown key must not get a working connection —
# rather than a particular rejection format, so this does not break the day
# Reverb rewords the refusal.
if grep -qa "pusher:connection_established" <<<"$bad"; then
    fail "an unknown app key got a working connection"
else
    pass "unknown app key was refused"
fi

echo
if [ "$FAILED" -ne 0 ]; then
    echo -e "\033[31msmoke test FAILED\033[0m"
    exit 1
fi
echo -e "\033[32msmoke test passed\033[0m"
