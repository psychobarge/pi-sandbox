# Plan — `pi --keys`: choose which proxied keys a session gets

Goal: a session only reaches the providers you picked at launch. Today every
key set in `API_KEYS` (and found in the Keychain) opens its keyproxy route for
the whole session, whatever model pi uses: a DeepSeek session can
`curl http://keyproxy:8787/openai/…` and spend the OpenAI key. The sidecar
cannot tell pi from the agent (same container, same rights), so the only real
fix is not giving it the key. A route without a key already returns 404
(`activeRoutes()` in `proxy/keyproxy.mjs`), so nothing changes in the proxy.

## Behaviour

- `pi --keys deepseek` → only `DEEPSEEK_API_KEY` (plus `TAVILY_API_KEY`, see
  below) is read from the Keychain and handed to the sidecar. The others are
  not read at all, so they are absent from the sidecar's env too.
- `TAVILY_API_KEY` is always loaded (if listed in `API_KEYS`), whatever
  `--keys` says: web search is needed in every session, and forgetting it would
  silently turn search off. `--keys` selects the model providers only;
  `tavily` in the list is accepted and changes nothing.
- Names are the route names (`deepseek`, `openai`, `tavily`), mapped to
  `<NAME>_API_KEY`. Other `API_KEYS` entries (no route) are also filtered by
  their lowercase name minus `_api_key`, so `--keys` gives one rule for every key.
- No `--keys` → today's behaviour (every `API_KEYS` entry). Not a breaking change.
- `--keys ""` or `--keys none` → no model key; Tavily still loaded, so the
  sidecar still starts. To drop Tavily too, remove it from `API_KEYS`.
- Unknown name (`--keys deepsek`) → error and exit before docker starts, listing
  the valid names. A typo must not silently launch a session without a key.
- Known name but key missing from the Keychain/env → same warning path as
  today (it is just skipped); print `⚠ deepseek requested but no key found`.

Optional, decide while implementing: `KEYS=(deepseek tavily)` in `pi.conf` as
the default when `--keys` is absent. Skip unless asked: `API_KEYS` already is
that list.

## Changes

1. `pi.sh`, top: parse `--keys <list>` / `--keys=<list>` before anything else.
   pi.sh takes no argument today, so a small `while`/`case` loop is enough;
   reject any other argument with a usage line.
2. `pi.sh`, the `ALLOWED` relaunch (`exec "$SCRIPT"`, ~line 90): pass the
   arguments on (`exec "$SCRIPT" "$@"`). Without it, answering `y` to
   "Add this folder" drops `--keys` and relaunches with every key — the exact
   leak this plan closes.
3. `pi.sh`, key loop (~line 122): `continue` on any `$k` not in the selection
   and not `TAVILY_API_KEY`, **before** the Keychain read.
4. `test-pi-sandbox.sh`: cases for selection kept / others dropped, unknown
   name refused, no flag = all keys, relaunch keeps the flag, Tavily kept with
   `--keys deepseek` and with `--keys none`. Same style as the
   existing launcher tests (no Docker, no network).
5. README: one line in the usage section, and update the "Every proxied key can
   be spent" point in "What the sandbox does not protect" to point at `--keys`.
6. CHANGELOG: `### Added` under `[Unreleased]`.

## Limits (say them in the README)

- Switching model mid-session to a provider not in `--keys` fails (404 from the
  proxy, pi shows an error). Relaunch with the right list.
- It narrows *which* keys can be spent, not *how much*: the selected keys stay
  fully usable by the agent. A spending cap at the provider is still the only
  bound on that.

## Out of scope

- Enabling routes from the model chosen in pi: pi can change model mid-session
  and the agent can call the proxy directly, so it would protect nothing.
- Per-route model allowlist or request quota in the proxy: possible later, only
  if `--keys` + provider caps turn out not to be enough.
