# Plan — run Pi-Bolt instead of pi in the sandbox

Goal: the container runs [Pi-Bolt](https://github.com/opensec-git/Pi-Bolt)
(pi compiled ahead of time to one native executable) instead of pi on Node,
like pi-sandbox-windows already does. Same volume, same keyproxy, same
`models.json`.

## Study

**What it is.** An independent MIT fork (OpenSec, not affiliated with pi's
authors). Bun bundles pi, an AOT compiler turns it into native code, one
executable, no Node needed. It reads `~/.pi/agent` as is. Bolt 1.0.3 ships
pi 1.4.0 (= upstream latest; 1.4.0 was out 2026-10-21, Bolt 1.0.0 on 10-23).

**Gains that matter here** (their numbers, Linux, one CPU, vs pi 1.4.0 on Node 24):

| | Pi-Bolt | pi on Node |
|---|---|---|
| Ready to type | 41 ms | 423 ms |
| Write 400 KB via tool call | 1.2 s | 143.7 s |
| CPU, 60k-char streamed answer | 2.3 s | 18.6 s |
| Memory after 40 prompts | 117 MB | 521 MB |

- Startup: ~0.4 s saved, partly hidden by `docker run` + sidecar start.
- The real win is long sessions: CPU while streaming, big file writes, and
  RAM — which comes out of the Docker VM's budget.
- Parity with pi-sandbox-windows: one behaviour, one doc.

**Risks.**
- **Trust / supply chain.** Very young (38 npm versions in ~2 weeks), one org,
  unaffiliated. The sandbox limits the damage: keys never enter the container
  (keyproxy), so a bad binary can spend keys and read `ALLOWED` folders — the
  same exposure as a bad extension, not worse than that. Mitigation: pin
  SHA-256 per arch (as for rtk) and verify `SHA256SUMS.sshsig` at bump time.
- **Lag behind upstream pi.** 2 days for 1.4.0. Acceptable; the updater simply
  follows Bolt releases instead of pi.dev.
- **Extensions.** Default build interprets run-time extensions (pi-web-access
  etc.); `bun:ffi` extensions fail. The `-jit` build fixes both, ~5% slower on
  pi itself. `pi-bolt compile` writes into the executable → lost in an
  ephemeral container: not used.
- **Compat to verify** (not documented upstream): `models.json` `baseUrl`
  overrides (the keyproxy depends on it) and `TAVILY_BASE_URL` in pi-web-access.
  Should hold (same pi core), must be tested.
- glibc ≥ 2.17 required: Debian trixie is fine (no musl).

**Verdict: yes**, once the two compat checks pass.

## Implementation

1. **`Dockerfile.pi`**
   - Keep `node:24-trixie-slim`: the sidecar runs `node /keyproxy.mjs` from this
     image, and `pi-bolt install npm:…` / python tools still need it.
   - Replace the `npm install -g @earendil-works/pi-coding-agent@…` line with a
     pinned release download, copied from the rtk block:
     `ARG PI_BOLT_VERSION=1.0.3`, `ARG PI_BOLT_SHA256_X86_64`,
     `ARG PI_BOLT_SHA256_AARCH64`; asset `pi-bolt-linux-{x64,arm64}-jit.tar.gz`
     (`.tar.gz`, so no xz-utils), `sha256sum -c`, install to
     `/usr/local/bin/pi-bolt`, `pi-bolt --version` as a smoke test.
   - Build variant: **`-jit`** (extensions are part of normal use). Align with
     what pi-sandbox-windows picked.
   - `ENTRYPOINT ["pi-bolt"]`.
2. **`update-pi-sandbox.sh`**
   - `pi_latest_version`: read the `releases/latest` redirect of
     `opensec-git/Pi-Bolt` (`Location: …/tag/bolt-v1.0.3` → `1.0.3`) — no API
     call, no rate limit. Keep the 2 s timeout and empty-on-failure.
   - `image_versions`: `pi-bolt --version; rtk --version` (check the exact
     output format; `-jit` ends with `JIT on`).
   - Rebuild: `sed` repins `PI_BOLT_VERSION` + both hashes from the release's
     `SHA256SUMS`, after `ssh-keygen -Y verify` of `SHA256SUMS.sshsig` against
     their public key committed in the repo (refuse the bump if it fails).
   - Labels: `pi-bolt v…` instead of `pi v…`.
3. **`pi.sh`** — nothing to change except anything that names `pi` as the
   in-container binary. If Pi-Bolt has an env var to turn off its startup
   update notice / `pi-bolt update`, set it (the image is the update path).
4. **`test-pi-sandbox.sh`** — update the `pi --version; rtk --version` mocks
   and the `status_case` labels; add a pin check for `PI_BOLT_*` like the rtk
   tarball pin test; updater test for the `bolt-v` tag parsing.
5. **Docs** — README (what runs inside, `!pi-bolt install npm:…`, a line in
   "does not protect" about trusting a third-party build), CHANGELOG 1.3.0,
   `install.sh` messages if they name pi.

## Checks before merge

- Build arm64 locally, x64 via CI (or `docker buildx --platform linux/amd64`).
- Existing volume: old sessions resume, installed extensions still load.
- DeepSeek (or any proxied provider) answers → `baseUrl` override works.
- Tavily web search works → `TAVILY_BASE_URL` honoured.
- `docker stats` during a long session vs current image (RAM/CPU).
- `./test-pi-sandbox.sh` green.

Rollback: `git revert` — the volume format is pi's, unchanged.
