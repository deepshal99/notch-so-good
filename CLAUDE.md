# Notch So Good

The world's smallest coworker lives in your Mac's notch. A little 3D character (Peek, by default) watches Claude Code so you don't have to, and has absolutely no chill.

## Tech Stack
- Swift / SwiftUI, macOS 14+ (Sonoma)
- Swift Package Manager (no Xcode required for pre-built installs)
- Island design tokens (spacing, concentric radii, type scale) live in `NotchSoGood/Views/IslandStyle.swift`; card and pill geometry the window controller needs before layout lives in `NotchNotificationView.Metrics` and `PillLayout`.
- Custom NSPanels for the notch (pill, cards); the menu bar item and its panel are our own `MenuBarController` (NSStatusItem + clear panel), not MenuBarExtra, so the menu can take the island's shape
- Only Peek is offered (`CharacterKind.available`); the other characters stay in the engine. Each character has its own finishes (`CharacterKind.finishes`), and a finish can come in tones (`CharacterFinish.tones`, the user's pick kept per finish in `CharacterSettings`)
- The landing page lives in `site/` (static, no build). Its Peek is a WebGL port of `CharacterShaderSource`/`CharacterEngine` in `site/peek.js`: keep the two shaders in step when a finish changes. `site/dev/README.md` has the tools
- Hooks: Notch So Good only answers "allow" after a user click; anything it wouldn't ask about gets no decision so the agent's own rules decide. Installers merge with the user's own hooks
- Notch characters (Peek, Tail, Roost, Bubble) are signed-distance fields raymarched in a Metal shader (`NotchSoGood/Character/`), compiled from source at runtime because `swift build` doesn't compile `.metal` files. Choreography and Bubble's physics live in `CharacterEngine.swift`.
- Debug builds can render offscreen snapshots: `.build/out/Products/Debug/NotchSoGood --snapshots <dir>` (runs alongside an installed copy, starts no servers)
- Replies from the notch: Claude's Stop also runs a `Reply` hook with `asyncRewake` (2.1.287+) that waits up to an hour for text typed on the finished card; exit 2 with the text on stderr wakes Claude. Typing in the terminal (UserPromptSubmit) cancels it
- Card shortcuts (`HotkeyManager`) are ⌃⌥ + A/D/S/1–6/R/N/O, registered only while a card that uses them is up; holding ⌃⌥ shows them on the card (`ShortcutHints`). ⌃⌥R brings the app forward so the panel gets keys, then hands focus back
- Full-screen apps: a panel that has been around a while stops following into full-screen spaces, so every card gets a new `NotchPanel` and the pill's is renewed when the space changes (`checkSpaces`, `FullScreenSpace`). Don't go back to reusing one panel
- Claude Code / Codex CLI hook integration over a per-user Unix socket (`/tmp/notchsogood-<uid>.sock`). Approvals come from the agents' `PermissionRequest` hook; questions and plans from PreToolUse with `updatedInput`. Claude shows its own prompt beside a waiting `PermissionRequest` hook, so approvals wait an hour; PreToolUse blocks, so those wait two minutes
- Hook installs are `HookInstaller/agent_hooks.py` (the `.sh` files are thin wrappers). Codex trusts each hook by its exact text and place: never change the Codex command, order or timeout, or everyone has to approve the hooks again
- `HookInstaller/test_app.py` runs the real app and the real hook on a private socket with see-through windows (`--statecheck`, `Debug/StateCheck.swift`), beside an installed copy. New card or session behaviour gets a test there
- `site/changelog.html` and `site/privacy.html` are written by `site/dev/pages.py` (release.sh runs it). The privacy page, README and `Telemetry.swift` list what's sent: keep them the same
- Updates: Sparkle with our own EdDSA key and a self-signed release certificate (no Apple Developer account); `release.sh` publishes

## Build
```bash
bash build-app.sh        # builds .app bundle
open NotchSoGood.app     # launch
bash HookInstaller/install-all-hooks.sh  # install hooks for every detected agent
bash run-tests.sh        # every check, about a minute
```

## Design Context

### Users
Developers using Claude Code in their terminal. They tab away while Claude works and need a glanceable, delightful way to know when Claude needs them — without intrusive OS notifications. The notification appears at the notch and should feel native to macOS.

### Brand Voice
**Weird, warm, technically precise.** The character is the personality: a character, not a mascot. Copy should be conversational and slightly absurd ("Peek has no chill") while the product itself is Apple-level polished. Never corporate. Never boring. The kind of tool you tell your friends about because it made you smile.

### Aesthetic Direction
- **Primary reference:** Apple Dynamic Island — black, seamless notch integration, precise animations, feels like part of the hardware
- **Secondary reference:** Raycast / Arc Browser — modern macOS power-tool aesthetic, clean dark UI, slightly playful touches
- **Anti-references:** No corporate/enterprise notification feel. Not too plain — needs character and delight via the character and subtle motion.
- **Theme:** Dark-only. Pure black background blending with the notch. Content uses soft muted accent colors (green, blue, orange, purple) — never harsh neon.

### Design Principles
1. **Hardware-native feel** — The notification should feel like a built-in macOS feature, not a third-party overlay. Seamless notch blending, system-consistent shadows, and precise positioning.
2. **The character is the soul** — Peek (or Tail, Roost, Bubble) is the personality of the app. It should be prominent, animated, and expressive — never an afterthought.
3. **Delightful restraint** — Animations should be springy and satisfying but not excessive. Colors should be soft accents on black, never overwhelming. Every detail is intentional.
4. **Glanceable clarity** — A developer should understand the notification type and message in under 1 second. Strong visual hierarchy: mascot expression → accent color → title → message.
5. **Invisible when idle** — Zero presence when not notifying. No persistent UI besides a subtle menubar icon. Appears and disappears gracefully.
