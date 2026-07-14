# Laravel Reverb — HubDev image

The container image [HubDev](https://hubdev.io) runs when you switch **Laravel Reverb** to Docker mode.

`ghcr.io/hubdev-io/laravel-reverb`

## Why this image exists

Reverb is not a standalone server. `reverb:start` is an artisan command, so it only runs from inside a Laravel project — which means running it natively requires PHP *and* Composer on your machine, plus a `composer create-project` you have to sit through before the first socket ever opens.

This image **is** that project, resolved once here so it never has to be resolved on your machine. Pull it and you have Reverb, with no PHP and no Composer installed anywhere.

One HubDev-managed instance serves **every** Laravel site you connect to it. Reverb supports multiple applications in a single process, so each site gets its own credentials, its own allowed origins and its own channels, without a process per site.

## How the apps get in

The one thing not baked into the image is the apps array — the per-site credentials. Those arrive at container start in **`HUBDEV_REVERB_APPS`**, a JSON array that HubDev renders from the sites you have connected:

```json
[
  {
    "app_id": "blog",
    "key": "RU9srRdeOhwSWMesRlgYRY-LaIM",
    "secret": "zzywyYVwO_BKEJhVBnJL7bEtiUbl5cWZaEBwRP2g3U0",
    "allowed_origins": ["blog.test"]
  }
]
```

Extra keys are ignored. An entry missing `app_id`, `key` or `secret` is skipped rather than allowed to take the server down — one malformed app must not cost every other site its WebSockets.

Passing the apps as an environment variable rather than mounting a config file is deliberate. A single-file bind mount breaks the moment the file is rewritten: config is written atomically (write to a temp file, rename over the target) and a rename swaps the inode, so the container would keep reading the file it mounted at start and silently never see a new site. Environment variables have no such failure mode, and they cost nothing on the hosts where bind mounts hurt most.

## Configuration

| Variable | Default | Purpose |
|---|---|---|
| `HUBDEV_REVERB_APPS` | `[]` | JSON array of apps. See above. |
| `REVERB_SERVER_HOST` | `0.0.0.0` | Address Reverb binds **inside** the container. |
| `REVERB_SERVER_PORT` | `8080` | Port Reverb binds **inside** the container. |
| `APP_KEY` | *(random per container)* | Laravel formality. Minted fresh at start if unset. |

Binding `0.0.0.0` inside the container is not an exposure: the host decides what to publish, and HubDev publishes to `127.0.0.1` only, then serves it over TLS at `wss://reverb.test`.

The image needs no database, no Redis and no queue worker, and it is configured so that it never reaches for one.

## Running it by hand

```bash
docker run --rm -p 127.0.0.1:8080:8080 \
  -e HUBDEV_REVERB_APPS='[{"app_id":"demo","key":"demo-key","secret":"demo-secret","allowed_origins":["*"]}]' \
  ghcr.io/hubdev-io/laravel-reverb:1.0.0
```

Then connect a Pusher-protocol client to `ws://127.0.0.1:8080/app/demo-key`.

To see exactly which versions a given tag contains:

```bash
docker run --rm --entrypoint sh ghcr.io/hubdev-io/laravel-reverb:1.0.0 \
  -c 'grep -A1 "\"name\": \"laravel/reverb\"" composer.lock'
```

## Development

```bash
docker build -t hubdev-reverb:dev .
./scripts/smoke-test.sh hubdev-reverb:dev
```

The smoke test does not settle for "the container started". Reverb can boot, bind its port and still refuse every handshake because the apps array never reached it — which looks exactly like a healthy release until someone tries to use it. So the test drives the Pusher protocol for real: a key that **is** in `HUBDEV_REVERB_APPS` must get `pusher:connection_established`, and a key that is not must not.

CI runs that same script against every pull request, and again before anything is pushed to the registry.

## Releasing

Tags drive publication. Nothing publishes on a merge to `main` — an image people pull should be the result of a decision, not of a merge.

```bash
git tag v1.0.1
git push origin v1.0.1
```

That builds `linux/amd64` and `linux/arm64` (Apple Silicon is most of the Mac install base; an amd64-only image would leave those users in slow emulation) and pushes `ghcr.io/hubdev-io/laravel-reverb:1.0.1`.

There is deliberately **no `latest` tag**. HubDev pins an exact tag in its service catalog, so a rolling tag would buy nothing and cost the ability to roll back — a bad push to `latest` reaches every user at once, with no earlier tag to fall back to.

The image version is its own thing, not Reverb's. Bumping the Reverb or Laravel version means editing the pinned constraints in the `Dockerfile` and cutting a new image tag.

> **First release only:** GHCR packages are created private. After the first successful publish, open the package under the organisation's *Packages* tab → *Package settings* → *Change visibility* → **Public**. Until that is done, nobody can pull the image anonymously and HubDev's Docker mode will fail with an authentication error.

## Notes

Without `ext-event`, ReactPHP falls back to `StreamSelectLoop`, which is capped at `FD_SETSIZE` (1024) concurrent connections. That ceiling is theoretical on a development machine, so the extension is left out to keep the image lean. If it ever stops being theoretical, add `ext-event` (it needs `libevent-dev` at build time) and ReactPHP will pick it up on its own.

## License

MIT.
