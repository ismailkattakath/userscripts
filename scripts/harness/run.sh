#!/usr/bin/env bash
# Headless userscript harness. Usage (from anywhere in the repo):
#   nix run .#harness -- <probe> [stock|script|both] [url]
#   <probe> is a path, or a name under scripts/harness/probes/<script>/ (".mjs" optional)
#   nix run .#harness -- --sign-in <profile> <url>
#   The ONE windowed launch: opens Chrome for Testing on profiles/<profile> for the
#   operator to sign in by hand, then quit (Cmd-Q). Only ever on the operator's say-so —
#   it takes his focus, which is what every other path here refuses to do.
# Env: USERSCRIPT (default github-pulls-running-checks.user.js), VH (viewport height),
#      SCHEME (dark|light), PROFILE (run headless on profiles/<name> instead of a fresh
#      signed-out context), TAG (a probe's screenshot label). Playwright and the Chrome
#      for Testing build it expects both come from this repo's pinned nixpkgs, resolved
#      on first use (not in CI's closure).
set -euo pipefail
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
REPO="$(git -C "$HERE" rev-parse --show-toplevel)"
SCRIPT="${USERSCRIPT:-github-pulls-running-checks.user.js}"
STATE="${XDG_STATE_HOME:-$HOME/.local/state}/userscripts-harness"
mkdir -p "$STATE/shots"
probe="${1:?usage: run.sh <probe> [stock|script|both] [url] | run.sh --sign-in <profile> <url>}"; shift
read -r PW BR < <(nix build --no-link --print-out-paths --inputs-from "$REPO" nixpkgs#playwright-test nixpkgs#playwright-driver.browsers | paste -sd' ' -)
if [[ "$probe" == --sign-in ]]; then
  name="${1:?usage: run.sh --sign-in <profile> <url>}"; site="${2:?usage: run.sh --sign-in <profile> <url>}"
  [[ "$name" =~ ^[a-z0-9][a-z0-9_-]*$ ]] || { echo "profile name must be [a-z0-9_-]: $name" >&2; exit 64; }
  mkdir -p "$STATE/profiles/$name"
  chmod 700 "$STATE/profiles" "$STATE/profiles/$name"   # it will hold session cookies
  exe=$(find "$BR"/chromium-*/ -type f \( -path '*MacOS/Google Chrome for Testing' -o -path '*chrome-linux*/chrome' \) -print -quit)
  [[ -n "$exe" ]] || { echo "no Chrome for Testing under $BR" >&2; exit 1; }
  echo "sign in at $site in the window that opens, then quit it (Cmd-Q); headless runs need the profile free"
  exec "$exe" --user-data-dir="$STATE/profiles/$name" --use-mock-keychain --no-first-run --no-default-browser-check "$site"
fi
if [[ ! -f "$probe" ]]; then probe="$HERE/probes/${SCRIPT%.user.js}/${probe%.mjs}.mjs"; fi
# GM_addStyle shim: like Violentmonkey's, it queues until there is a root to append to,
# because addInitScript runs before <html> exists.
{
  cat <<'SHIM'
window.GM_addStyle = (css) => { const s = document.createElement('style'); s.textContent = css; const put = () => { const r = document.head || document.documentElement; if (r) { r.appendChild(s); return true; } return false; }; if (!put()) { const mo = new MutationObserver(() => { if (put()) mo.disconnect(); }); mo.observe(document, { childList: true, subtree: true }); } return s; };
SHIM
  # Violentmonkey's document-start runs once <html> exists; addInitScript runs
  # before it, where document.documentElement is null (civitai's script threw 12x
  # on that, 2026-11-26). So the body waits for the root, as the manager would.
  echo '(function nixRun() { if (!document.documentElement) { new MutationObserver((m, o) => { if (document.documentElement) { o.disconnect(); nixRun(); } }).observe(document, { childList: true }); return; }'
  cat "$REPO/$SCRIPT"
  echo '})();'
} > "$STATE/inject.js"
node --check "$STATE/inject.js"
NODE_PATH="$PW/lib/node_modules" PLAYWRIGHT_BROWSERS_PATH="$BR" HARNESS_STATE="$STATE" \
  exec node "$HERE/runner.mjs" "$probe" "$@"
