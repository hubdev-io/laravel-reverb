<?php

/*
|--------------------------------------------------------------------------
| Reverb configuration — HubDev image
|--------------------------------------------------------------------------
|
| The apps array is deliberately NOT baked into this file. It arrives at
| container start in HUBDEV_REVERB_APPS: a JSON array, one object per site
| the user has connected to Reverb, each carrying its own credentials and
| allowed origins. HubDev renders it from the same list it renders the
| native mode's config from, so a site behaves identically either way.
|
| Passing the apps as an environment variable rather than mounting a config
| file is a deliberate choice. A single-file bind mount would break the
| moment the file is rewritten: HubDev writes config atomically (write to a
| temp file, rename over the target), and a rename swaps the inode — the
| container would keep reading the file it mounted at start and silently
| never see a new site. Environment variables have no such failure mode, and
| they cost nothing on the hosts where bind mounts hurt most (Windows, macOS).
|
| Shape of one entry — extra keys (site, created_at) are ignored:
|
|   {
|     "app_id": "blog",
|     "key": "...",
|     "secret": "...",
|     "allowed_origins": ["blog.test"]
|   }
|
| An entry missing app_id, key or secret is skipped rather than allowed to
| take the whole server down: one malformed app must not cost every other
| site its WebSockets.
|
*/

$apps = [];

$decoded = json_decode((string) env('HUBDEV_REVERB_APPS', '[]'), true);

if (is_array($decoded)) {
    foreach ($decoded as $app) {
        if (! is_array($app)) {
            continue;
        }

        if (! isset($app['app_id'], $app['key'], $app['secret'])) {
            continue;
        }

        // An app with no origins would be unreachable from a browser. Falling
        // back to "*" keeps it usable; HubDev always sends the site's domain.
        $origins = $app['allowed_origins'] ?? null;

        if (! is_array($origins) || $origins === []) {
            $origins = ['*'];
        }

        $apps[] = [
            'app_id' => (string) $app['app_id'],
            'key' => (string) $app['key'],
            'secret' => (string) $app['secret'],
            'options' => [
                'host' => null,
                'port' => null,
                'scheme' => null,
                'useTLS' => false,
            ],
            'allowed_origins' => array_values(array_map('strval', $origins)),
            'ping_interval' => 60,
            'activity_timeout' => 30,
            'max_message_size' => 10_000,
        ];
    }
}

return [

    'default' => 'reverb',

    'servers' => [

        'reverb' => [
            // This is the address *inside* the container. The host port is the
            // container's business only insofar as Docker publishes it; HubDev
            // publishes 127.0.0.1:<configured port> and points Caddy at the
            // same address, so this pair never has to be reasoned about from
            // the outside.
            'host' => env('REVERB_SERVER_HOST', '0.0.0.0'),
            'port' => (int) env('REVERB_SERVER_PORT', 8080),
            'hostname' => null,
            'options' => [
                'tls' => [],
            ],
            'max_request_size' => 10_000,
            'scaling' => [
                'enabled' => false,
                'channel' => 'reverb',
                'server' => [
                    'url' => null,
                    'host' => null,
                    'port' => 6379,
                    'username' => null,
                    'password' => null,
                    'database' => 0,
                ],
            ],
            'pulse_ingest_interval' => 15,
            'telescope_ingest_interval' => 15,
        ],

    ],

    'apps' => [
        'provider' => 'config',
        'apps' => $apps,
    ],

];
