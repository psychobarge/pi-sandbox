# pi-sandbox

[![version](https://img.shields.io/github/v/tag/psychobarge/pi-sandbox?label=version)](https://github.com/psychobarge/pi-sandbox/tags)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue)](LICENSE)
[![pi companion](https://img.shields.io/badge/pi-companion-8A2BE2)](https://pi.dev)
[![macOS](https://img.shields.io/badge/macOS-Docker-2496ED)](https://orbstack.dev)

Run the [pi](https://pi.dev) coding agent in a Docker container on macOS. The
agent sees **only the folders you allow**: not your home directory, not
`~/.ssh`, not your host `~/.pi/agent`, and never your API keys. It has limits:
see [what the sandbox does not protect](#known-limitations-what-the-sandbox-does-not-protect).

Also available for Windows / PowerShell:
[pi-sandbox-windows](https://github.com/psychobarge/pi-sandbox-windows),
at the same security level.

## Features

- **Allowed folders only** : each folder in `ALLOWED` is mounted at its real path, nothing else
- **Keys stay outside** : a proxy sidecar adds the real key, the agent only sees `proxy`
- **21 providers** : DeepSeek, Anthropic, OpenAI, Gemini, Mistral… ready with no setup
- **Keychain storage** : keys live in the macOS Keychain, not in a dotfile
- **Default extensions** : spec mode, plan mode, ask mode, web access… installed on first launch
- **Fast pi** : runs [Pi-Bolt](https://github.com/opensec-git/Pi-Bolt), pi compiled to native code (faster start, less CPU and RAM)
- **Fewer tokens** : [rtk](https://github.com/rtk-ai/rtk) compresses shell output
- **Auto-updates** : each launch checks pi and rtk and rebuilds the image in the background
- **Persistent** : sessions, settings and extensions survive across launches

## Install

Requires Docker ([OrbStack](https://orbstack.dev) or Docker Desktop).

```bash
git clone https://github.com/psychobarge/pi-sandbox && cd pi-sandbox
./install.sh
```

The installer builds the image, asks for your API keys (stored in the macOS
Keychain) and installs the `pi` command. Then, from any project:

```bash
cd ~/my-project
pi
```

The first time, pi asks to add the folder to the allowed list. Answer `y`.
That's it.

## Use

### Configuration

Everything lives in `pi.conf` (created from `pi.conf.example`, gitignored):

```bash
ALLOWED=(                     # folders the agent may see
  "$HOME/my-project"
)
API_KEYS=(DEEPSEEK_API_KEY OPENAI_API_KEY TAVILY_API_KEY)   # see "Supported keys"
```

Edit it, quit pi (`Ctrl-D`) and relaunch. Sessions, settings and extensions are
kept across launches.

To add or change a key later:

```bash
security add-generic-password -U -s pi-sandbox -a OPENAI_API_KEY -w
```

A key exported in your shell **overrides the Keychain** for that launch. This is
not safe: the key sits in plain text in your shell config or history, readable by
any program on your Mac. **Use the Keychain to keep your keys secure.**

### Sessions on your Mac

Sessions live in the `pi-agent-home` volume, where Mac tools cannot read them.
To keep them in a Mac folder instead (for a session browser such as
[pi-sessions](https://github.com/psychobarge/pi-sessions)), set in `pi.conf`:

```bash
SESSIONS_DIR="$HOME/.pi/agent/sessions"
```

On the next launch, with no other pi session running, the sessions already in
the volume are copied there. The volume keeps the originals in
`sessions-moved-to-host`. Once you have checked the copy, you can delete that
backup:
`docker run --rm -v pi-agent-home:/a --entrypoint rm pi-sandbox -rf /a/sessions-moved-to-host`.
The folder must not be pi-sandbox, inside it, or contain it.

### Supported keys

For these keys, add the name to `API_KEYS` and store the key in the Keychain
(command above). Nothing else to set up: the agent only sees the value `proxy`,
and pi uses the key right away.

| Key | Provider | Used by |
|-----|----------|---------|
| `ANTHROPIC_API_KEY` | Anthropic | pi models |
| `ANT_LING_API_KEY` | Ant Ling | pi models |
| `BASETEN_API_KEY` | Baseten | pi models |
| `CEREBRAS_API_KEY` | Cerebras | pi models |
| `DEEPSEEK_API_KEY` | DeepSeek | pi models |
| `GEMINI_API_KEY` | Google Gemini | pi models |
| `GROQ_API_KEY` | Groq | pi models |
| `HF_TOKEN` | Hugging Face | pi models |
| `KIMI_API_KEY` | Kimi Coding | pi models |
| `META_API_KEY` | Meta | pi models |
| `MINIMAX_API_KEY` | MiniMax (global) | pi models |
| `MISTRAL_API_KEY` | Mistral | pi models |
| `MOONSHOT_API_KEY` | Moonshot AI (global, not `moonshotai-cn`) | pi models |
| `NVIDIA_API_KEY` | NVIDIA | pi models |
| `OPENAI_API_KEY` | OpenAI | pi models |
| `QWEN_TOKEN_PLAN_API_KEY` | Qwen Token Plan (international) | pi models |
| `TAVILY_API_KEY` | Tavily | web search (pi-web-access) |
| `TOGETHER_API_KEY` | Together AI | pi models |
| `XAI_API_KEY` | xAI | pi models |
| `XIAOMI_API_KEY` | Xiaomi MiMo | pi models |
| `ZAI_API_KEY` | Z.ai | pi models |

Any other key in `API_KEYS` is passed to the agent as a plain env var, readable
by it (pi warns you at launch).

## Extensions

Installed on first launch (`config/settings.json`):

| Extension | What it does |
|---|---|
| [pi-spec-mode](https://github.com/psychobarge/pi-spec-mode) | Writes feature specs with the agent and keeps them true to the code |
| [@narumitw/pi-plan-mode](https://www.npmjs.com/package/@narumitw/pi-plan-mode) | Plan mode: the agent plans before it edits |
| [pi-ask-mode](https://www.npmjs.com/package/pi-ask-mode) | Ask mode: questions without edits |
| [pi-ask-user](https://www.npmjs.com/package/pi-ask-user) | Lets the agent ask you questions |
| [pi-web-access](https://www.npmjs.com/package/pi-web-access) | Web search and page fetching |
| [@dietrichgebert/ponytail](https://www.npmjs.com/package/@dietrichgebert/ponytail) | Smallest-change coding mode |
| rtk hook | Compresses shell output (installed by `install.sh`) |

With the DeepSeek opt-in of `install.sh`, also
[pi-deepseek-peak](https://github.com/psychobarge/pi-deepseek-peak).

An existing `pi-agent-home` volume keeps its settings: a default added later
is not installed there, run `!pi install npm:<package>` for it.

To add your own, from inside a pi session, then reload:

```
!pi install npm:@author/package
/reload
```

Extensions run with the agent's permissions: only install what you trust.

## Updates

Automatic. Each launch checks for new Pi-Bolt and rtk releases and rebuilds
the image in the background; relaunch to use it. A Pi-Bolt release is only
taken if its checksums are signed by Pi-Bolt's release key. To update right away:

```bash
./update-pi-sandbox.sh
```

## How it works

- **Isolation** — only the folders in `ALLOWED` are mounted, at their real path.
  pi's data lives in Docker volumes, never in your host `~/.pi` (except the
  sessions, if you set `SESSIONS_DIR`).
- **Keys stay outside** — the container only sees the value `proxy`. A small
  sidecar ([`proxy/keyproxy.mjs`](proxy/keyproxy.mjs)) adds the real key to
  requests sent to the [supported providers](#supported-keys). The agent can
  use a key but not read it.
- **pi runs as Pi-Bolt** — [Pi-Bolt](https://github.com/opensec-git/Pi-Bolt)
  is pi compiled ahead of time to native code (JIT build, so npm extensions
  stay fast). It uses pi's own `~/.pi/agent`: sessions, settings and extensions
  are the same. `pi --version` shows both versions.
- **Fewer tokens** — [rtk](https://github.com/rtk-ai/rtk) compresses the output
  of shell commands.

## Known limitations: what the sandbox does not protect

Plain pi has every one of these limits, and more: there the agent sees your
whole Mac and reads your keys. This list is what is left once it runs here.

| | Limitation | What to do |
|---|---|---|
| 🔴 | **Written files can run on your Mac**: git hooks, `.envrc`, `package.json` scripts… | Review the agent's changes before running anything |
| 🔴 | **`/login` in pi** saves the key where the agent can read it | Never use `/login`: store keys in the Keychain |
| 🟠 | **Files in allowed folders** are readable: `.env`, tokens, credentials | Keep secrets out of them |
| 🟠 | **Keys can be spent.** The agent could call any proxied provider, whatever model you picked: with a DeepSeek and an OpenAI key, a session on a DeepSeek model can still call the OpenAI API. **This is true of pi without the sandbox too** (there it can even read the keys) | Keep only the keys you use and set a spending cap on each |
| 🟠 | **pi's config persists and the agent can rewrite it.** The `pi-agent-home` volume (`settings.json`, `extensions/`, `web-search.json`…) survives across sessions. A compromised agent (prompt injection) can leave an extension or a config entry there that runs again in every later session, with access to your allowed folders. It never gets the real keys or leaves the container | If in doubt: `docker volume rm pi-agent-home` then `./install.sh` (this also deletes your sessions and installed extensions) |
| 🟢 | **pi is a third-party build.** [Pi-Bolt](https://github.com/opensec-git/Pi-Bolt) is made by OpenSec, not by pi's authors, and ships as a compiled binary. A bad release could do what a bad extension can (read allowed folders, spend keys), never read the keys. Releases are pinned by SHA-256 and their signature is checked before each update | Nothing to do; to go back to pi on Node, revert to pi-sandbox 1.4.0 |
| 🟢 | **Any path of a provider's host** can be called with its key, not only the model API (account or billing endpoints on the same host, for example) | Refuse chosen paths with `KEYPROXY_BLOCK_PATHS` in `pi.conf` (see `pi.conf.example`) |
| 🟢 | **Keys without a proxy route** (not in [supported keys](#supported-keys)) are passed to the agent as plain env vars | pi warns you at launch: prefer a supported key |
| 🟢 | **`SESSIONS_DIR` is writable by the agent.** Nothing in it runs on your Mac, but a Mac tool that reads the session files reads what the agent wrote, including each session's working directory | Treat those files as untrusted input |

🔴 your action is needed · 🟠 keep in mind · 🟢 low risk or opt-in

## Troubleshooting

| Problem | Fix |
|---------|-----|
| `failed to connect to the docker API` | Start OrbStack / Docker Desktop |
| `⚠ folder not found` | Fix the path in `ALLOWED` |
| pi doesn't see a folder | Add it to `ALLOWED`, then relaunch |
| Provider not authenticated | `security find-generic-password -s pi-sandbox -a <KEY> -w` should print the key |
| macOS asks for Keychain access every launch | Click *Always Allow* |
| `❌ keyproxy failed to start` | The lines printed below it give the reason |

## Develop

```bash
./test-pi-sandbox.sh   # host-side checks: no Docker, no network, no repo writes
```

## Changelog

See [CHANGELOG.md](CHANGELOG.md).

## My other pi extensions & tools

| Extension/tool | What it does | Install |
|---|---|---|
| [pi-spec-mode](https://github.com/psychobarge/pi-spec-mode) | Writes feature specs with the agent and keeps them true to the code | `pi install npm:pi-spec-mode` |
| [pi-memory-forge](https://github.com/psychobarge/pi-memory-forge) | Gives the agent a per-project memory across sessions | `pi install npm:pi-memory-forge@beta` |
| [pi-deepseek-peak](https://github.com/psychobarge/pi-deepseek-peak) | Shows DeepSeek peak-hour status and corrects session prices | `pi install npm:pi-deepseek-peak` |
| [pi-deepseek-vision](https://github.com/psychobarge/pi-deepseek-vision) | Gives DeepSeek vision through a local or remote vision LLM | `pi install npm:pi-deepseek-vision` |
| [pi-sessions](https://github.com/psychobarge/pi-sessions) | Terminal UI for browsing, previewing, resuming and managing Pi sessions | `pipx install pi-sessions-tui` |

## License

MIT
