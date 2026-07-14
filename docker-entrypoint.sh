#!/bin/sh
set -e

# Laravel resolves the encrypter while it boots and refuses to start without
# APP_KEY. This container serves no HTTP, holds no session and encrypts
# nothing — the secrets that actually matter are the per-app Reverb secrets,
# which HubDev generates and passes in HUBDEV_REVERB_APPS. So APP_KEY here is
# a formality.
#
# It is still minted fresh per container rather than baked into the image. A
# constant APP_KEY in a public image is a constant that everyone has, and
# "it doesn't matter here" is exactly the reasoning that ages badly the first
# time someone reuses this image for something that does encrypt.
if [ -z "${APP_KEY}" ]; then
    APP_KEY="base64:$(head -c 32 /dev/urandom | base64 | tr -d '\n')"
    export APP_KEY
fi

# A cached config would freeze the apps array at whatever it was when the
# cache was written — which, for a build-time cache, is empty. The whole point
# of HUBDEV_REVERB_APPS is that it is read at start. Never let a stale cache
# shadow it.
rm -f /app/bootstrap/cache/config.php

exec "$@"
