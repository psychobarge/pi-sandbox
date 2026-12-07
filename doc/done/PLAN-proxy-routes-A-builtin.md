# Plan — proxy routes, lot A: built-in providers

**Status: implemented on branch `feature/proxy-routes-builtin`.** Deviations
from the text below, found while checking pi 1.4.0's provider code:
- Upstreams follow pi's own base URLs: Gemini is `…googleapis.com/v1beta`
  (pi sets `apiVersion: ""`), Mistral is `https://api.mistral.ai` (pi appends
  `v1/…`).
- No header column: the sidecar replaces the dummy `proxy` in whichever auth
  header the client used (`authorization`, `x-api-key`, `x-goog-api-key`).
  Needed anyway: pi's OpenRouter provider sends Bearer for some models and
  `x-api-key` for others. Table entries are `KEY|/prefix|upstream`.
- OAuth check: Anthropic, OpenAI, xAI and OpenRouter share their provider id
  with `/login`. Decision: keep the static `models.json`; every built-in route
  is always sent (loaded key or not) and a credential other than `proxy` is
  forwarded unchanged, so `/login` works whenever the sidecar runs. `/login`
  stays discouraged in the README; the sidecar still starts only with a key.

Goal: the user only lists key names in `API_KEYS`. Every well-known provider
is built in (URL, auth header, redirection already wired) and listed in the
README. Custom providers come later, in lot B (`PLAN-proxy-routes-B-custom.md`).

Today the route list lives twice: `ROUTES` in `proxy/keyproxy.mjs` and the
`case DEEPSEEK_API_KEY|OPENAI_API_KEY|TAVILY_API_KEY` in `pi.sh` (plus the
hardcoded `TAVILY_BASE_URL`). After this change there is one table, in `pi.sh`.
The sidecar knows no provider: it receives the table and validates it.

## Why a built-in table and not name-derived rules

Deriving everything from the name (`FOO_API_KEY` → `FOO_BASE_URL`, Bearer) is
wrong too often: Anthropic uses `x-api-key`, Gemini `x-goog-api-key`, pi's own
providers ignore env base URLs and read `config/models.json`, and each client
picks its own variable name. Each provider is checked once, by us, and stored
with its real values. Only the route prefix is derived (it is internal).

## Current state (what redirects each client)

| Key | Sidecar route | How the client inside pi reaches `keyproxy` |
|-----|---------------|---------------------------------------------|
| `DEEPSEEK_API_KEY` | `/deepseek` → `https://api.deepseek.com` | `config/models.json` `providers.deepseek.baseUrl` (mounted `:ro`) |
| `OPENAI_API_KEY` | `/openai` → `https://api.openai.com/v1` | `config/models.json` `providers.openai.baseUrl` |
| `TAVILY_API_KEY` | `/tavily` → `https://api.tavily.com` | env `TAVILY_BASE_URL`, hardcoded in `pi.sh` |

## 1. What the user writes

```bash
API_KEYS=(ANTHROPIC_API_KEY TAVILY_API_KEY)
```

- built-in name → proxied, nothing else to do.
- unknown name → unchanged: `⚠ $k has no proxy route, exposed to the agent`.

Route prefix = name minus `_API_KEY`, lowercased, `_` → `-`
(`OPENROUTER_API_KEY` → `/openrouter`).

## 2. The built-in table

One `case` in `pi.sh` giving, per key: upstream, auth header, base-URL env var
(only where a client reads one). `config/models.json` gets a `baseUrl` for each
LLM provider of the table, like DeepSeek/OpenAI today, so picking that model in
pi just works.

Candidates — **each line is verified before it ships**, in pi's source in the
image (as was done for pi-web-access in `dist/index.js`). An unverified
provider is left out, not guessed:

| Key | Upstream | Header | Redirect |
|-----|----------|--------|----------|
| `DEEPSEEK_API_KEY` | `https://api.deepseek.com` | Bearer | models.json (today) |
| `OPENAI_API_KEY` | `https://api.openai.com/v1` | Bearer | models.json (today) |
| `TAVILY_API_KEY` | `https://api.tavily.com` | Bearer | `TAVILY_BASE_URL` (today) |
| `ANTHROPIC_API_KEY` | `https://api.anthropic.com` | `x-api-key` | models.json |
| `GEMINI_API_KEY` | `https://generativelanguage.googleapis.com` | `x-goog-api-key` | models.json |
| `MISTRAL_API_KEY` | `https://api.mistral.ai/v1` | Bearer | models.json |
| `GROQ_API_KEY` | `https://api.groq.com/openai/v1` | Bearer | models.json |
| `XAI_API_KEY` | `https://api.x.ai/v1` | Bearer | models.json |
| `OPENROUTER_API_KEY` | `https://openrouter.ai/api/v1` | Bearer | models.json |

Per provider, check:
- the upstream path and auth header;
- the `baseUrl` form pi's provider expects;
- **subscription login (OAuth)**: does pi's `/login` for this vendor (e.g.
  Claude Pro/Max) use the same provider id? If so, a `baseUrl` in
  `models.json` sends the subscription traffic to keyproxy too (404 without a
  key, or the OAuth token replaced by the API key with one). For such a
  provider, either `pi.sh` writes `models.json` itself with the `baseUrl` of
  the loaded keys only (temp file, mounted `:ro` like today), or the provider
  stays out of the table. Decide once the check is done; no OAuth clash → the
  static `models.json` stays.

Scope: the providers pi supports natively, plus Tavily. The README holds the
user-facing copy of this list (§6); a test keeps the two in sync.

## 3. Transport to the sidecar

`pi.sh` builds `KEYPROXY_ROUTES`: one `KEY|/prefix|upstream|header` entry per
key actually loaded (header empty = Bearer), entries separated by `;` on one
line (no newline in a `docker -e` value to worry about; `;` is refused in a
URL by the validation below). It is reset (`KEYPROXY_ROUTES=""`) before the
loop, so a value exported in the calling shell never reaches the sidecar. Then
`export` and `-e KEYPROXY_ROUTES` in `PROXY_ENV`, like the keys. No temp file,
nothing in argv; the entries hold no secret. `ROUTES` is removed from
`keyproxy.mjs`.

`pi.sh` loop, per `API_KEYS` entry: look up the built-in table. Proxied →
`PROXY_ENV+=(-e "$k")`, `ENV_ARGS+=(-e "$k=proxy")`, the base-URL var if the
table has one, the route entry. `install.sh` (greps/appends `DEEPSEEK_API_KEY`)
still works.

### Startup error must be visible

An invalid table makes the sidecar exit at once. With `--rm` the container and
its logs are gone before the readiness loop reads them, and the existing hint
`check: docker logs $PROXY` points to nothing. Fix:
- drop `--rm` from the sidecar `docker run` (the EXIT trap already does
  `docker rm -f "$PROXY"`, and the stale cleanup uses `docker ps -a`);
- in the readiness loop, stop as soon as
  `docker inspect -f '{{.State.Running}}' "$PROXY"` is not `true`, so a crash
  does not wait the full 5 s;
- on failure, print `docker logs "$PROXY" 2>&1 | tail -n 5`.

## 4. Validation at the trust boundary (`keyproxy.mjs`)

The sidecar holds the keys, so it validates the table and refuses to start on
any error (a typo must stop the launch, never silently drop or expose a key).
`parseRoutes(text)` splits on `;` and returns
`[{ env, prefix, upstream, header }]` or throws
`invalid route "<entry>": <reason>`:

- 4 fields; `env` matches `^[A-Z_][A-Z0-9_]*$`;
- `prefix` is one segment `^/[a-z0-9-]+$`, unique;
- `upstream`: `new URL()` parses, `https:` only, no userinfo, no query, no
  fragment, no `;`;
- `header` empty or `^[a-z0-9-]+$`.

Lot B feeds user-written entries through the same function: no extra check
needed then.

Headers (`proxyHeaders`): drop incoming `authorization`, `proxy-authorization`,
`host`, `connection` **and the route's header** (pi sends `x-api-key: proxy`:
it must be replaced, not duplicated); then set `authorization: Bearer <key>` or
`<header>: <key>`.

The host is never chosen by the agent: it comes from `pi.sh`, which the agent
cannot write (`holds_repo`; `models.json` is `:ro`). The request path stays
the only agent-controlled input, with the existing protections untouched:
exact prefix match (`routeFor`), URL built by setters + host re-check
(`targetFor`), no redirect following. The agent can still call **any path** of
the upstream host (`/v1/../x` leaves the base path, not the host): for
OpenRouter (`/api/v1`) that is the whole site with the key. Say it in the
README.

## 5. Tests

`proxy/keyproxy.mjs --selftest` (run by CI, `.github/workflows/test.yml`):
- fixture from a `KEYPROXY_ROUTES` string (replaces `for (const r of ROUTES)`);
  every existing assertion stays;
- `parseRoutes` rejects: `http://`, userinfo, `?query`, `;` in the URL, prefix
  `/a/b`, `/..`, `/A`, duplicate prefix, wrong field count, bad env name, bad
  header;
- `x-api-key` route: raw key in `x-api-key`, no `authorization`, incoming
  `x-api-key: proxy` replaced; Bearer route unchanged;
- startup with a bad table exits non-zero and prints `invalid route`.

`test-pi-sandbox.sh` (the docker stub also dumps `$KEYPROXY_ROUTES` to
`$ARGS_LOG.routes` on `run -d`):
- **compat**: the existing keyproxy block (`API_KEYS=(TAVILY_API_KEY)`) passes
  unchanged, plus `-e KEYPROXY_ROUTES` on the sidecar and the table is exactly
  `TAVILY_API_KEY|/tavily|https://api.tavily.com|`;
- **built-in with header**: `ANTHROPIC_API_KEY` → `ANTHROPIC_API_KEY=proxy` in
  pi, `…|x-api-key` in the table;
- key not found in env/Keychain → absent from the table;
- `KEYPROXY_ROUTES` exported in the calling shell → not in the table;
- README built-in list and the `pi.sh` table name the same keys;
- every `providers.*.baseUrl` in `config/models.json` points to
  `http://keyproxy:8787/<prefix>` of a built-in key (catches a table/models.json
  drift);
- crashed sidecar (existing STUB4 case) now prints the sidecar logs and does
  not wait the 5 s.

## 6. Docs

- README "Configuration" → new subsection **Supported keys**: table of the
  built-in keys (key name, provider, what uses it: pi model / web search). One
  sentence: list the name in `API_KEYS`, store the key in the Keychain, done.
- `pi.conf.example`: `API_KEYS` with a pointer to "Supported keys".
- README "How it works": "adds the real key to requests sent to the supported
  providers".
- README "What the sandbox does not protect": "Keys with no route (not
  supported) are passed as plain env vars"; and: the agent can call any path
  of a provider's host with the key (whole site for OpenRouter).
- `proxy/keyproxy.mjs` header comment: the table comes from `pi.sh`,
  validated at startup.
- `CHANGELOG.md`: `### Added` — built-in proxy routes for Anthropic, Gemini,
  Mistral, Groq, xAI, OpenRouter (the verified ones); `### Fixed` — sidecar
  startup errors are shown.

## 7. Compatibility

An existing `pi.conf` only has bare names: the three current ones keep their
route, other built-ins become proxied (better: they were exposed), unknown ones
stay exposed with the warning. No fallback, no migration.

## Not doing

Custom providers (lot B), query-string keys, signed requests, per-route
path/method allowlists, a separate routes file.
