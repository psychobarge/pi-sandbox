# Plan — proxy routes, lot B: custom providers in `pi.conf`

Prerequisite: lot A (`PLAN-proxy-routes-A-builtin.md`) shipped. Do not start
before. Start only when a real provider outside the built-in table is needed.

Goal: any other provider that takes its key in a header is a technical but
documented `PROXY_ROUTES` entry in `pi.conf`, no code change. Lot A already
does the hard part (table sent to the sidecar, `parseRoutes` validation,
custom auth header): this lot only adds a user-written source of entries.

Since lot A shipped, the sidecar finds the dummy in any auth header itself:
drop the optional header field below, entries are `KEY|upstream`.

## 1. What the user writes

```bash
API_KEYS=(ANTHROPIC_API_KEY FOO_API_KEY)
# KEY | upstream (https only) | auth header (optional, default "Authorization: Bearer")
PROXY_ROUTES=(
  "FOO_API_KEY|https://api.foo.example/v1"
  "BAR_API_KEY|https://api.bar.example|x-api-key"
)
```

- `PROXY_ROUTES` entry → proxied at `http://keyproxy:8787/<prefix>` (same
  prefix rule as lot A). The user redirects the client (`baseUrl` in
  `config/models.json`, or `-e FOO_BASE_URL=http://keyproxy:8787/foo` in
  `DOCKER_ARGS`). The key must also be in `API_KEYS` (that list still says
  which keys a launch loads); an entry whose key is not in `API_KEYS` is
  ignored.
- a `PROXY_ROUTES` entry for a built-in key overrides its upstream and header
  (compatible gateway). The built-in **base-URL variable is kept**: an override
  of `TAVILY_API_KEY` still sets `TAVILY_BASE_URL`, so search keeps going
  through the proxy. Its `models.json` `baseUrl` is unchanged (same prefix).
- invalid entry (name not `^[A-Z_][A-Z0-9_]*_API_KEY$`, bad field count) → `❌`
  and exit before docker starts. URL and header are checked by the sidecar's
  `parseRoutes` (lot A), which refuses to start. `PROXY_ROUTES` absent → no
  custom route; every existing `pi.conf` is in that case.
- `unset PROXY_ROUTES` before `source ./pi.conf`: custom routes come from
  `pi.conf` only, never from the calling shell.

The launch prints the prefix of each custom route
(`→ FOO_API_KEY proxied at http://keyproxy:8787/foo`) so the user knows what to
put in the client.

## 2. `pi.sh`

In the key loop, before the built-in lookup: look for a `PROXY_ROUTES` entry
with that key (split with `IFS='|' read -r`, bash 3.2: no `declare -A`). Found
→ build the route entry from it, keep the built-in base-URL var if any. The
name regex is checked here because the name is used in `${!k}`, `-e`, and to
derive the prefix.

## 3. Tests (`test-pi-sandbox.sh`)

- **custom**: `PROXY_ROUTES=("FOO_BAR_API_KEY|https://api.foo.test")` +
  `API_KEYS=(FOO_BAR_API_KEY)` → `/foo-bar`, Bearer, no warning, launch line
  prints the proxy URL, real value never in any docker args;
- **custom header**: `"BAR_API_KEY|https://api.bar.test|x-api-key"` →
  `…|x-api-key` in the table;
- **override**: `PROXY_ROUTES=("OPENAI_API_KEY|https://gw.test/v1")` → that URL
  in the table; override of `TAVILY_API_KEY` still sets `TAVILY_BASE_URL`;
- route whose key is not in `API_KEYS` → not in the table;
- `"TOKEN|https://x.test"` and a 4-field entry → refused, no docker run;
- `PROXY_ROUTES` exported in the calling shell → ignored.

## 4. Docs

- README → new subsection **Other providers (advanced)**, step by step:
  1. store the key: `security add-generic-password -U -s pi-sandbox -a FOO_API_KEY -w`;
  2. add it to `API_KEYS` and a `PROXY_ROUTES` line (format, https only,
     optional header for non-Bearer APIs, e.g. `x-api-key`);
  3. relaunch: pi prints `FOO_API_KEY proxied at http://keyproxy:8787/foo`;
  4. point the client at that URL: `baseUrl` in `config/models.json` for a pi
     model, or `-e <VAR>=http://keyproxy:8787/foo` in `DOCKER_ARGS` for a tool
     that reads a base-URL variable (check its docs for the name);
  5. without step 4 the client calls the real API with the key `proxy` and
     gets a 401: nothing leaks, it just does not work.
  Limits: the key must go in a header; query-string keys (`?key=`) and signed
  requests (AWS) cannot be proxied. A route sends the key to the host you
  write, so double-check it — the agent can call it with any path.
- `pi.conf.example`: a commented `PROXY_ROUTES` example pointing to "Other
  providers".
- README "How it works" and "What the sandbox does not protect": mention
  `PROXY_ROUTES` next to the supported providers.
- `CHANGELOG.md`: `### Added` — other providers with `PROXY_ROUTES` in
  `pi.conf`.

## Not doing

Query-string keys, signed requests, custom prefixes, custom base-URL variables
in `PROXY_ROUTES` (use `DOCKER_ARGS`), a separate routes file.
