# Plan — run Pi-Bolt instead of pi in the sandbox

Goal: the container runs [Pi-Bolt](https://github.com/opensec-git/Pi-Bolt)
(pi compiled ahead of time to one native executable) instead of pi on Node,
like pi-sandbox-windows already does. Same volume, same keyproxy, same
`models.json`.

Study updated 2026-12-11 (first version was written against Bolt 1.0.3 / pi 1.4.0).

## Study

**What it is.** An independent MIT fork (OpenSec, not affiliated with pi's
authors). Bun + JavaScriptCore compile pi ahead of time into one executable,
no Node needed. It reads `~/.pi/agent` as is (sessions, settings, `packages`).
Default branch `pi-bolt`, ~927 stars, ~13.7k commits, releases every few days.

**State on 2026-12-11.** Latest `bolt-v1.4.1` (2026-12-10) ships **pi 1.9.0**.
pi-sandbox pins pi 1.8.0, so Bolt is currently ahead, not behind. Bolt's
version numbers are its own (1.4.1 ≠ pi 1.4.1): never compare them with pi's.

**Gains that matter here** (their numbers, Linux, one CPU, vs pi on Node 24):

| | Pi-Bolt | pi on Node |
|---|---|---|
| Ready to type | 41 ms | 423 ms |
| Write 400 KB via tool call | 1.2 s | 143.7 s |
| CPU, 60k-char streamed answer | 2.3 s | 18.6 s |
| Memory after 40 prompts | 117 MB | 521 MB |

- Startup: ~0.4 s saved, mostly hidden by `docker run` + sidecar start.
- The real win is long sessions: CPU while streaming, big file writes, and
  RAM — which comes out of the Docker VM's budget.
- Parity with pi-sandbox-windows: one behaviour, one doc.
- No image-size gain: Node stays (keyproxy sidecar runs `node /keyproxy.mjs`
  from this image).

**Risks.**
- **Trust / supply chain** (main one). A compiled binary cannot be read like an
  npm package. The keyproxy bounds the damage: keys never enter the container,
  so a bad binary can spend keys and read `ALLOWED` folders — the same exposure
  as a bad extension. Mitigation: pin SHA-256 per arch (as for rtk) and verify
  the release signature at bump time.
- **Signature format unknown.** The old plan assumed `SHA256SUMS.sshsig`; no
  such file was seen. Bolt's installer verifies `SHA256SUMS` "with OpenSSL 3,
  `ssh-keygen` (OpenSSH 8.1+), or an installed Pi-Bolt". Read their
  `install.sh` and `keys/` before writing the check. Simpler alternative: every
  archive has a GitHub build attestation (`gh attestation verify <file>
  -R opensec-git/Pi-Bolt`), but that makes `gh` a bump-time dependency.
- **Extensions.** Default build interprets run-time extensions (slow for heavy
  ones such as pi-web-access) and fails on `bun:ffi` (`bun:ffi requires the
  JIT`). Use the **`-jit`** build (~5% slower on pi itself). `pi-bolt compile`
  writes into the executable → lost in an ephemeral container: not used.
  `pi-bolt doctor` lists `bun:ffi` extensions.
- **Compat to verify** (not documented, no open issue about it): `models.json`
  `baseUrl` overrides (the keyproxy depends on it) and `TAVILY_BASE_URL` in
  pi-web-access. Same pi core, so expected to hold — must be tested.
- **Defaults to turn off.** Self-update (off by default, force with
  `PIBOLT_NO_AUTO_UPDATE=1`: the image is the update path). Built-in Herdr
  integration is **on** by default: disable with `"-builtin:herdr"` in the
  `extensions` setting. Remote control is off by default.
- **Network.** No telemetry documented. A crash prints a link to
  `https://pi-bolt.opensec.in/crash/…` (encoded stack trace); not confirmed
  whether anything is sent automatically — check in their source/`SECURITY.md`.
- **Virtual memory.** Compiled code reserves ~10 GB of address space; under an
  address-space limit (`ulimit -v` in `DOCKER_ARGS`) it falls back to bytecode.
  Works from a ~100 MB container memory limit. No issue with today's `docker run`.
- **Young and fast-moving.** 24 open issues (2026-12-11), mostly Windows/Android
  update bugs; a few extension crashes (#387) and an RPC crash on many parallel
  image reads (#374).
- glibc ≥ 2.17 required: Debian trixie is fine (no musl; no musl build on arm64).

**Verdict: yes**, once the two compat checks pass and the signature check is
settled. Effort ~half a day with tests.

## Progress (2026-12-11, branch `feat/pi-bolt`)

Spike results (arm64, Pi-Bolt 1.4.1 = pi 1.9.0, `-jit`):
- `models.json` `baseUrl`: requests identical to pi on Node for deepseek,
  anthropic, google, openai (fake keyproxy: same path, same `proxy` auth).
- Archive is a folder (219 MB `pi` binary + `native/*.node` + assets), not a
  single file: installed to `/opt/pi-bolt`, symlinked as `pi` and `pi-bolt`.
  Image +19 MB (671 vs 652 MB).
- `pi --version` → `1.9.0 (Pi-Bolt 1.4.1, linux-arm64-jit, JIT on)`.
- Signature: `SHA256SUMS.sshsig` exists; `ssh-keygen -Y verify -I pi-bolt
  -n pi-bolt-release` with the ed25519 key from their `install.sh` → Good.
- Extensions on a copy of the real volume: all 9 load under JIT, `doctor`:
  no problem. First load fills the jiti cache (pi-web-access 1.7 s), then 37 ms.
  Startup with extensions: 47 ms vs 227 ms on Node.
- Herdr built-in is inert outside a Herdr pane: left alone (step 2 dropped).

Done: Dockerfile.pi, update-pi-sandbox.sh (signed bump), tests (110 green),
README, CHANGELOG. Left: x64 build, Tavily search through keyproxy in a real
session, `docker stats` on a long session, crash-report network check.

## Implementation

1. **`Dockerfile.pi`**
   - Keep `node:24-trixie-slim` (keyproxy sidecar; npm for run-time extension installs).
   - Replace the `npm install -g @earendil-works/pi-coding-agent@…` line with a
     pinned release download, copied from the rtk block:
     `ARG PI_BOLT_VERSION=1.4.1`, `ARG PI_BOLT_SHA256_X86_64`,
     `ARG PI_BOLT_SHA256_AARCH64`; asset `pi-bolt-linux-{x64,arm64}-jit.tar.gz`
     (`.tar.gz`, so no xz-utils), `sha256sum -c`, install to
     `/usr/local/bin/pi-bolt`, `pi-bolt --version` as a smoke test.
     x64 `-jit` targets AVX2; check whether a `-baseline-jit` exists for old CPUs
     (only `-baseline` was seen).
   - `ln -s pi-bolt /usr/local/bin/pi`: keeps `!pi install npm:…`, the README
     and the updater's `pi --version` valid.
   - `ENTRYPOINT ["pi-bolt"]`.
2. **`config/settings.json`** — add `"-builtin:herdr"` to `extensions`.
   Existing volumes keep their settings: mention it in the CHANGELOG.
3. **`update-pi-sandbox.sh`**
   - `pi_latest_version`: read the `releases/latest` redirect of
     `opensec-git/Pi-Bolt` (`Location: …/tag/bolt-v1.4.1` → `1.4.1`) — no API
     call, no rate limit. Keep the 2 s timeout and empty-on-failure.
   - `image_versions` (line 38): `pi-bolt --version; rtk --version` (check the
     exact output format; `-jit` may append a suffix).
   - Rebuild (line 108): `sed` repins `PI_BOLT_VERSION` + both hashes from the
     release's `SHA256SUMS`, after the signature check (refuse the bump if it fails).
   - Labels: `pi-bolt v… (pi v…)` so the user sees the pi version too.
4. **`pi.sh`** — add `-e PIBOLT_NO_AUTO_UPDATE=1` to the `docker run`. Nothing else.
5. **`test-pi-sandbox.sh`** — update the `pi --version; rtk --version` mocks
   (lines 247, 292, 300) and the `status_case` labels; add a pin check for
   `PI_BOLT_*` like the rtk tarball pin test; updater test for `bolt-v` tag parsing.
6. **Docs** — README (what runs inside; a row in "does not protect" about
   trusting a third-party build), CHANGELOG, `install.sh` messages if they name pi.

## Checks before merge

- Build arm64 locally, x64 via CI (or `docker buildx --platform linux/amd64`).
- Existing volume: old sessions resume, installed extensions still load
  (`pi-bolt doctor` inside the container).
- DeepSeek (or any proxied provider) answers → `baseUrl` override works.
- Tavily web search works → `TAVILY_BASE_URL` honoured.
- No outbound call besides the providers/keyproxy during a session (and on a crash).
- `docker stats` during a long session vs current image (RAM/CPU).
- `./test-pi-sandbox.sh` green.

Rollback: `git revert` — the volume format is pi's, unchanged.
