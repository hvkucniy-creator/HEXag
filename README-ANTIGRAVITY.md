# HEXag — Hex + Google Antigravity

**HEXag** is a fork of [anomalyco/hex](https://github.com/anomalyco/hex) that adds native **Google Antigravity** support to Hex's `F9` Annotate workflow alongside OpenCode.

## What this fork adds

- **Live Antigravity chats in the `F9` dropdown:** Press `F9`, record your screen + voice + red ink marks, press `F9` again, and pick any active Antigravity conversation (`AG` badge) or OpenCode session (`OC` badge) from the same searchable list.
- **`+AG New Antigravity chat`:** Create a brand-new Antigravity conversation directly from the `F9` dropdown with your annotation attached.
- **Provider filter in Settings › Annotate:** Choose `Antigravity + OpenCode` (default), `Antigravity only`, or `OpenCode only`.
- **Official Antigravity Sidecar bridge (`sidecar/hex-bridge/`):** Zero hacks or reverse engineering — runs as a documented Antigravity sidecar using `ConversationService/ListConversations`, `ConversationService/CreateConversation`, and `agentapi send-message --as-user`.
- **Automatic `hex-annotate` skill install:** Installs Hex's `hex-annotate` skill into `~/.gemini/config/skills/hex-annotate/` so Antigravity agents automatically inspect `contact-sheet.webp` / `frames/` via `read_file`.
- **Upstream auto-updater disabled:** Prevents official Hex releases from overwriting this fork.

## Quick install (Windows x64 Release)

### Option 1 — One-click installer (Recommended)

1. Download **`HEXagSetup-3.8.1-antigravity-windows-x64.exe`** from [GitHub Releases](../../releases) and run it (no administrator rights needed).
   *(Because this community fork build is unsigned, Windows SmartScreen may prompt — click **More info → Run anyway**.)*
2. The installer automatically:
   - Installs `hex.exe` and `hex.com` into `%APPDATA%\hex\versions\3.8.1-antigravity\` (adding `hex` to PATH and Start Menu).
   - Installs the Antigravity sidecar bridge into `~/.gemini/config/sidecars/hex-bridge/` and enables it in `~/.gemini/config/config.json`.
   - Installs the `hex-annotate` skill into `~/.gemini/config/skills/hex-annotate/SKILL.md`.
   - Launches HEXag in the system tray.

### Option 2 — Portable ZIP + PowerShell script

1. Download and extract **`HEXag-3.8.1-antigravity-windows-x64.zip`** from [GitHub Releases](../../releases).
2. Run:

```powershell
powershell -ExecutionPolicy Bypass -File .\install-hexag.ps1
```

> **Requirements:** Google Antigravity Desktop App and Node.js 20+ on `PATH` (for the lightweight sidecar bridge; zero npm dependencies).

## Building from source (Windows x64)

```powershell
powershell -ExecutionPolicy Bypass -File .\scripts\setup-windows.ps1
cargo build --release --bin hex
powershell -ExecutionPolicy Bypass -File .\scripts\install-hexag.ps1
```

## How the architecture works

1. Antigravity launches `~/.gemini/config/sidecars/hex-bridge/server.mjs` automatically and injects `ANTIGRAVITY_LS_ADDRESS`, `ANTIGRAVITY_CSRF_TOKEN`, and `ANTIGRAVITY_AGENTAPI_EXE`.
2. `hex-bridge` binds strictly to `127.0.0.1` on an ephemeral port with a random 256-bit Bearer token and writes `~/.local/state/antigravity-hex/service.json`.
3. HEXag discovers `service.json` via `src/desktop/antigravity_service.rs`, merges live Antigravity conversations (`ag:<uuid>` + `ag:new`) with OpenCode sessions (`ses_…`) inside `crates/router`, and delivers `.hexannotation` bundles directly into the chosen chat.
