# syntax=docker/dockerfile:1

# =============================================================================
# HubDev — Laravel Reverb image
#
# Reverb is not a standalone binary: `reverb:start` is an artisan command and
# only runs from inside a Laravel project. So the project has to exist
# somewhere. Running it natively means every user needs PHP *and* Composer on
# their machine and has to sit through a `composer create-project` before they
# can open a socket.
#
# This image is that project, resolved once here so it never has to be
# resolved on a user's machine. What ships is a Laravel skeleton with
# laravel/reverb installed, no Composer, and no dev dependencies.
#
# The one thing NOT baked in is the apps array — the per-site credentials.
# Those arrive at container start in HUBDEV_REVERB_APPS (see config/reverb.php).
# =============================================================================


# --- builder: resolve the skeleton -------------------------------------------
FROM php:8.4-cli-alpine AS builder

COPY --from=composer/composer:2-bin /composer /usr/bin/composer

RUN apk add --no-cache git unzip

ENV COMPOSER_NO_INTERACTION=1 \
    COMPOSER_ALLOW_SUPERUSER=1

# Pinned on purpose. An unconstrained build resolves to whatever is newest on
# the day it runs, which means the image users get is decided by the calendar
# rather than by a decision someone made. Bump these deliberately.
ARG LARAVEL_VERSION=^12.0
ARG REVERB_VERSION=^1.6

WORKDIR /build

RUN composer create-project "laravel/laravel:${LARAVEL_VERSION}" app \
        --prefer-dist --no-progress \
 && cd app \
 && composer require "laravel/reverb:${REVERB_VERSION}" --no-progress \
 # Tinker is a REPL. The Laravel skeleton ships it as a production dependency,
 # which is reasonable for an application and pointless for a process whose
 # whole job is to hold sockets open. Dropping it takes psysh and php-parser
 # with it — a few megabytes, and an interactive shell that has no business
 # being in this image.
 && composer remove laravel/tinker --no-progress \
 && composer install --no-dev --optimize-autoloader --no-progress \
 # Everything below is dead weight in a container that serves no HTTP, runs no
 # migration and executes no test. .env goes too: the runtime reads real
 # environment variables, and a leftover .env would silently outrank them.
 && rm -rf tests database/database.sqlite .env .env.example \
 && rm -f bootstrap/cache/*.php


# --- runtime -----------------------------------------------------------------
FROM php:8.4-cli-alpine AS runtime

# pcntl is the one extension that has to be added: ReactPHP's event loop needs
# it to register signal handlers, which is what lets `docker stop` shut Reverb
# down gracefully instead of severing every open connection.
#
# Not ext-sockets — despite the name it plays no part here. ReactPHP listens
# through stream_socket_server() and picks its loop from ext-event/ext-ev/
# ext-uv, none of which is ext-sockets. Adding it would only buy a
# linux-headers build dependency.
#
# Not ext-event either, for now. Without it ReactPHP falls back to
# StreamSelectLoop, which is capped at FD_SETSIZE (1024) concurrent
# connections. That ceiling is theoretical on a development machine; if it
# ever stops being, see the README.
#
# Everything else Laravel needs (mbstring, ctype, openssl, tokenizer, posix)
# is already compiled into the base image.
RUN docker-php-ext-install -j"$(nproc)" pcntl

# A WebSocket server is long-lived and holds every connection in memory. The
# CLI default of 128M is sized for scripts that exit.
RUN echo 'memory_limit=512M' > /usr/local/etc/php/conf.d/zz-reverb.ini

COPY --from=builder --chown=www-data:www-data /build/app /app
COPY --chown=www-data:www-data config/reverb.php /app/config/reverb.php
COPY docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh
RUN chmod +x /usr/local/bin/docker-entrypoint.sh

WORKDIR /app

# The container has no database, no Redis and no queue worker, and it must not
# need any. Reverb polls the cache for its restart signal, so CACHE_STORE has
# to resolve to something — `file` writes under storage/framework and needs no
# extension at all. Laravel's own default (`database`) would drag in a DB
# connection this image has no reason to hold open.
#
# HUBDEV_REVERB_APPS defaults to an empty array so the image still boots when
# run by hand with no apps attached.
ENV APP_ENV=production \
    APP_DEBUG=false \
    LOG_CHANNEL=stderr \
    CACHE_STORE=file \
    SESSION_DRIVER=file \
    QUEUE_CONNECTION=sync \
    BROADCAST_CONNECTION=null \
    DB_CONNECTION=sqlite \
    REVERB_SERVER_HOST=0.0.0.0 \
    REVERB_SERVER_PORT=8080 \
    HUBDEV_REVERB_APPS=[]

# Binding 0.0.0.0 *inside* the container is correct and is not an exposure:
# the host decides what to publish, and HubDev publishes to 127.0.0.1 only.
EXPOSE 8080

USER www-data

HEALTHCHECK --interval=10s --timeout=3s --start-period=15s --retries=3 \
    CMD php -r '$p=(int)(getenv("REVERB_SERVER_PORT") ?: 8080); exit(@fsockopen("127.0.0.1",$p,$e,$s,2) ? 0 : 1);'

ENTRYPOINT ["docker-entrypoint.sh"]

# No --host/--port flags: they would be a second place to state the address,
# and the two would drift. config/reverb.php reads REVERB_SERVER_HOST/PORT and
# reverb:start falls back to the config when the flags are absent.
CMD ["php", "artisan", "reverb:start"]
