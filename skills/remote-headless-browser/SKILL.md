---
name: remote-headless-browser
description: >-
  Starts, verifies and troubleshoots the headless Chrome/Chromium that Antigravity's built-in
  /browser subagent needs on a headless Linux / Remote-SSH server, and hands the browser to the
  user for sign-ins. Use before any /browser or UI test on a server, when /browser reports a
  missing DevToolsActivePort, or when a page needs the user to sign in.
---

# Remote headless browser for `/browser`

Use: `/remote-headless-browser` (start or check the browser), or `/remote-headless-browser <what to test>`.

Never refuse `/browser` or UI testing because the server has no screen: start the headless
browser first.

## Every time, before invoking the browser subagent
```bash
agy-browser status || agy-browser start
```
(`agy-browser` is installed on PATH by this plugin; otherwise run
`bash <this skill's folder>/scripts/agy-browser`.) Other commands: `stop`, `restart`, `port`,
`doctor` (what is wrong, in one screen).

It runs Chrome/Chromium as the current user, headless, with its sandbox on, listening on
`127.0.0.1` only on an ephemeral port. The profile is `~/.config/agy-browser`, and
`~/.config/google-chrome` is a link to it: `/browser` (chrome-devtools-mcp `--autoConnect`)
reads `~/.config/google-chrome/DevToolsActivePort`, but Chrome refuses remote debugging when
its profile is its own default folder ("DevTools remote debugging requires a non-default data
directory"), so the profile cannot live there itself.

Why `--remote-debugging-port=0`: on Chromium 158+, a fixed port (like 9222) listens without
writing `DevToolsActivePort`, so `/browser` fails with `ENOENT`. Port 0 picks a free loopback port
and writes the file.

## If no browser is installed
`agy-browser doctor` says `browser: MISSING`. Installing needs root, so ask the user (or the
server admin) to run once:
```bash
sudo agy-browser install --user <the user Antigravity runs as>
```
It installs Google Chrome (.deb) on Ubuntu (Ubuntu's Chromium is a snap, which cannot use
`~/.config/google-chrome`), Chromium on Debian and RHEL-family systems, Arabic/Latin Noto fonts,
and a `agy-browser@<user>` systemd service (restart on failure, 2 GB memory cap). Node and `npx`
must be installed for chrome-devtools-mcp.

Antigravity running as root: Chromium's sandbox does not work as root, so set
`AGY_BROWSER_USER=<unprivileged user>`; `agy-browser start` then runs the browser as that user
and links root's `~/.config/google-chrome` to that user's `~/.config/agy-browser`.

## Verify
1. `agy-browser status` prints `running on 127.0.0.1:<port>`.
2. `agy-browser doctor` ends with no WARNING (the CDP port must not be on `0.0.0.0`).
3. Invoke the `browser` subagent on the target URL.

## User takeover (sign-in, captcha, 2FA)
Stop and hand over; never type the user's credentials yourself.
1. `agy-browser port` prints `<port>`.
2. Ask the user to forward it: the IDE's **Ports** tab, or
   `ssh -L <port>:127.0.0.1:<port> <user>@<server>`.
3. In local Chrome, open `chrome://inspect/#devices`, **Configure...** -> add `localhost:<port>`,
   then **inspect** the remote tab and sign in. The session stays in the profile for later runs.

## Troubleshooting
- `SingletonLock: File exists` or a hung browser: `agy-browser restart`.
- Comes up then dies: `agy-browser doctor` shows the last log lines. A "No usable sandbox" error
  on Ubuntu 24.04+ means a snap or unsandboxed build: use the `.deb` from `install`.
- Screenshot `Access denied`: the browser subagent saves screenshots under its own
  `.system_generated/steps/` folder; copy the file into the parent conversation's artifact folder
  (`~/.gemini/antigravity/brain/<conversation-id>/`) before `read_file` or linking it.
