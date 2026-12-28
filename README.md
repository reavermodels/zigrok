# zigrok

Command line client for [zrok](https://zrok.io), built on the
[`zrok-zig`](https://github.com/reavermodels/zrok-zig-sdk) Zig SDK.

[![CI](https://github.com/reavermodels/zigrok/actions/workflows/ci.yml/badge.svg)](https://github.com/reavermodels/zigrok/actions/workflows/ci.yml)
[![Release](https://github.com/reavermodels/zigrok/actions/workflows/release.yml/badge.svg)](https://github.com/reavermodels/zigrok/actions/workflows/release.yml)
[![License: Apache-2.0](https://img.shields.io/badge/license-Apache--2.0-blue.svg)](LICENSE)

[zrok](https://zrok.io) is an open-source, zero-trust sharing platform built on
[OpenZiti](https://openziti.io). `zigrok` talks to the zrok controller `api/v2`
REST API (zrok >= 2.0) and outputs JSON, so account, environment, share,
access, frontend and agent operations are easy to script from any shell.

## Compatibility

| | |
| --- | --- |
| API | zrok controller `api/v2` (zrok >= 2.0, e.g. `v2.0.11`) |
| Default endpoint | `https://api-v2.zrok.io` (the zrok.io service) |
| Authentication | account API token, sent as the `x-token` header |
| Zig | 0.17.1 (std only; the SDK is the sole dependency) |

## Installation

Grab a prebuilt binary from the
[releases page](https://github.com/reavermodels/zigrok/releases/latest) — Linux
(amd64/arm64), macOS (amd64/arm64) and Windows (amd64) — or build it from
source (requires Zig 0.17.1+):

```bash
zig build -Doptimize=ReleaseSafe
./zig-out/bin/zigrok --help
```

## Usage

```console
$ zigrok configuration
{
  "version": "v2.0.11 [d8e5316d]",
  "invitesOpen": true,
  "inviteTokenContact": "invite@zrok.io",
  ...
}

$ export ZROK2_API_TOKEN=<token>

$ zigrok env enable --description ci-runner
{ "identity": "zid-...", "cfg": "{...}" }

$ zigrok share create --env-zid zid-... \
    --share-mode public --backend-mode proxy --target http://localhost:8080
{
  "frontendProxyEndpoints": ["https://share.example.com"],
  "shareToken": "shr-..."
}

$ zigrok share create --env-zid zid-... \
    --share-mode public --backend-mode proxy --target http://localhost:8080 \
    --basic-auth user:pass                      # authScheme: basic
$ zigrok share create --env-zid zid-... \
    --share-mode public --backend-mode proxy --target http://localhost:8080 \
    --oauth-provider github --oauth-email-domain example.com   # authScheme: oauth
$ zigrok share create --env-zid zid-... \
    --share-mode private --backend-mode tcpTunnel --target 127.0.0.1:5432 \
    --access-grant dev@example.com              # closed share with grants (default)
$ zigrok share create --env-zid zid-... \
    --share-mode private --backend-mode socks --target "" --open   # open to any account
```

New shares are created **closed** (only `--access-grant` accounts can access
them) and with `authScheme: none`, matching the `zrok2` CLI defaults; pass
`--open` to open a share to any account.

`zigrok` manages the control plane only. It creates, updates and deletes
shares and accesses, but it does not transport traffic: the bytes flow over
the OpenZiti overlay, served by the environment binary or agent (`zigrok
agent share`/`agent access` drive an enrolled agent through the SDK).

```console
$ zigrok share list --env-zid zid-...
$ zigrok share get shr-...
$ zigrok metrics share shr-... --duration 24h
$ zigrok agent status zid-...
$ zigrok share delete --env-zid zid-... shr-...
$ zigrok env disable zid-...
```

## Authentication

Authenticated calls send the account API token as the `x-token` header, taken
from `--token` or the `ZROK2_API_TOKEN` environment variable:

| Variable | Meaning | Default |
| --- | --- | --- |
| `ZROK2_API_ENDPOINT` | Controller endpoint (`ZROK_API_ENDPOINT` works but is deprecated) | `https://api-v2.zrok.io` |
| `ZROK2_API_TOKEN` | Account API token | — |

The `--api` flag overrides the endpoint for a single call, e.g.
`zigrok --api http://localhost:18080 overview`.

## Building from source

```bash
zig build -Doptimize=ReleaseSafe
./zig-out/bin/zigrok --help
```

## The SDK behind it

`zigrok` is a thin shell over the
[`zrok-zig`](https://github.com/reavermodels/zrok-zig-sdk) SDK; if you want to
build zrok automation in Zig, use the SDK directly.

## License

Apache-2.0 — see [LICENSE](LICENSE).
