#!/usr/bin/env python3
"""Writes site/changelog.html (from release-notes/) and site/privacy.html.

release.sh runs it, so every release puts its own notes on the site.
    python3 site/dev/pages.py [version being released]
"""
import datetime, html, os, re, subprocess, sys

ROOT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "..")
os.chdir(ROOT)
RELEASING = sys.argv[1] if len(sys.argv) > 1 else None
GITHUB = "https://github.com/deepshal99/notch-so-good"

MARK = ('<svg class="mark" viewBox="0 0 32 32" aria-hidden="true"><rect x="3" y="5" width="26" height="23" rx="9"/>'
        '<rect x="10.5" y="11.5" width="3.4" height="9" rx="1.7" fill="#fff"/><rect x="18.1" y="11.5" width="3.4" height="9" rx="1.7" fill="#fff"/></svg>')


def page(path, title, description, body):
    text = f"""<!doctype html>
<!-- made by site/dev/pages.py: edit that, not this -->
<html lang="en">
<head>
  <meta charset="utf-8">
  <meta name="viewport" content="width=device-width, initial-scale=1, viewport-fit=cover">
  <title>{title} · Notch So Good</title>
  <meta name="description" content="{description}">
  <link rel="canonical" href="https://notchsogood.com/{path}">
  <meta property="og:title" content="{title} · Notch So Good">
  <meta property="og:description" content="{description}">
  <meta property="og:image" content="https://notchsogood.com/og.png">
  <meta property="og:url" content="https://notchsogood.com/{path}">
  <meta name="twitter:card" content="summary_large_image">
  <meta name="theme-color" content="#FFFFFF">
  <link rel="icon" href="/favicon.ico?v=2" sizes="any">
  <link rel="apple-touch-icon" href="/apple-touch-icon.png?v=2">
  <link rel="stylesheet" href="/styles.css">
  <link rel="stylesheet" href="/page.css">
</head>
<body>
  <div class="world" id="world" aria-hidden="true"><i></i><i></i></div>
  <div class="bezel" aria-hidden="true"><i class="tl"></i><i class="tr"></i></div>
  <div class="veil"></div>
  <div class="stage" aria-hidden="true"><canvas id="pagePeek"></canvas><div id="island"></div></div>
  <header class="bar">
    <a class="brand" href="/">{MARK}Notch So Good</a>
    <nav><a class="btn dark sm" href="{GITHUB}/releases/latest">Download</a></nav>
  </header>
  <main class="page">
{body}
    <footer class="foot">
      <span class="left">{MARK}<span>Made by <a href="https://github.com/deepshal99">deepshal99</a>. MIT licensed.</span></span>
      <nav><a href="/">Home</a><a href="/changelog">Changelog</a><a href="/privacy">Privacy</a><a href="{GITHUB}">GitHub</a></nav>
    </footer>
  </main>
  <script type="module" src="/page.js"></script>
</body>
</html>
"""
    assert "\u2014" not in text, "no em dashes on the site"
    with open(f"site/{path}.html", "w", encoding="utf-8") as f:
        f.write(text)


def released(version):
    out = subprocess.run(["git", "log", "-1", "--format=%cs", "v" + version], capture_output=True, text=True).stdout.strip()
    if out:
        return datetime.date.fromisoformat(out)
    return datetime.date.today() if version == RELEASING else None


def words(line):
    line = re.sub(r"(^|[\s(])\"", "\\1\u201c", line).replace('"', "\u201d").replace("'", "\u2019")
    return re.sub(r"`([^`]+)`", r"<code>\1</code>", html.escape(line, quote=False))


notes = sorted((f[:-3] for f in os.listdir("release-notes") if f.endswith(".md")), key=lambda v: [int(x) for x in v.split(".")], reverse=True)
sections = []
for version in notes:
    day = released(version)
    if not day:
        continue            # written, not out yet
    lines = [l.strip()[2:].strip() for l in open(f"release-notes/{version}.md", encoding="utf-8") if l.strip().startswith("- ")]
    sections.append(f"""    <section>
      <h2 id="{version}"><a href="#{version}">{version}</a></h2>
      <time datetime="{day.isoformat()}">{day.day} {day.strftime('%B %Y')}</time>
      <ul>
""" + "".join(f"        <li>{words(l)}</li>\n" for l in lines) + "      </ul>\n    </section>\n")
page("changelog", "Changelog", "What changed in every version of Notch So Good, newest first.",
     '    <h1>Changelog</h1>\n    <p class="lede">The app updates itself, so you probably have the newest already.</p>\n'
     + "".join(sections)
     + f'    <section><p>Older versions are on <a href="{GITHUB}/releases">GitHub</a>.</p></section>\n')

page("privacy", "Privacy", "What Notch So Good reads, what it sends, and how to turn it off.", f"""    <h1>Privacy</h1>
    <p class="lede">Your code, your prompts and your commands stay on your Mac. Here is everything else.</p>
    <section>
      <h2>What it reads</h2>
      <p>Your agents tell the app what they’re doing through hooks, over a private connection on your Mac that only your user account can open. The app shows it in the notch and forgets it when the session ends. The one thing it keeps, on your Mac, is how often you allow the same command, so it can suggest a rule.</p>
      <p>To show how much usage you have left, it uses the logins Claude Code and Codex already keep on your Mac. It asks Anthropic and OpenAI directly, and nobody else sees the answer. Switch an agent off in Settings and it stops asking about that one.</p>
    </section>
    <section>
      <h2>What it sends</h2>
      <ul>
        <li><b>Usage checks</b> to Anthropic and OpenAI, as above.</li>
        <li><b>Update checks</b> to GitHub, where new versions live.</li>
        <li><b>Anonymous counts</b> to Aptabase: installed, open today, used with an agent today (and which agent), a card answered (allow, deny, plan, answer or reply), restarted into an update.</li>
      </ul>
      <p>The counts carry the app version, the macOS version and your language. No name, no ID for you or your Mac, no file names, no prompts, no commands. Turn them off in Settings, under About.</p>
    </section>
    <section>
      <h2>This website</h2>
      <p>No cookies and no trackers. The Peek you pick is remembered in your own browser.</p>
    </section>
    <section>
      <h2>Check for yourself</h2>
      <p>The app is open source. The counts are all in <a href="{GITHUB}/blob/main/NotchSoGood/Services/Telemetry.swift">one file</a>, and the usage checks in <a href="{GITHUB}/blob/main/NotchSoGood/Services/UsageLimitsStore.swift">another</a>. Questions: <a href="mailto:hello@notchsogood.com">hello@notchsogood.com</a>.</p>
    </section>
""")

today = datetime.date.today().isoformat()
newest = released(notes[0]) or next(d for d in map(released, notes) if d)
with open("site/sitemap.xml", "w") as f:
    f.write('<?xml version="1.0" encoding="UTF-8"?>\n<urlset xmlns="http://www.sitemaps.org/schemas/sitemap/0.9">'
            + "".join(f"<url><loc>https://notchsogood.com/{p}</loc><lastmod>{newest.isoformat()}</lastmod></url>" for p in ("", "changelog", "privacy"))
            + "</urlset>\n")
print(f"changelog.html ({len(sections)} versions), privacy.html, sitemap.xml")
