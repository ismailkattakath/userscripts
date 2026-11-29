// A CANARY, signed out: does civitai serve headless Chrome the page, or Cloudflare's
// challenge? Measured 2026-11-26 and 2026-11-29: `challenge: true`, stock and script alike
// ("Just a moment...", 0 images), so this script's fast loop is Claude in Chrome, not the
// harness (CLAUDE.md "Fast loop"). When this flips to false, the harness works here again.
// A PROFILE does not get around the challenge, and bypassing bot detection is off-limits.
// Run: USERSCRIPT=civitai-declutter.user.js nix run .#harness -- smoke both https://civitai.com/images
export default async ({ page, mode, shots }) => {
  await page.waitForTimeout(6000);
  const info = await page.evaluate(() => ({
    title: document.title.slice(0, 60),
    route: document.documentElement.getAttribute('data-nix-civitai-route'),
    imgs: document.querySelectorAll('main img, #main img').length,
    links: document.querySelectorAll('a[href^="/images/"]').length,
    header: (() => { const h = document.querySelector('header'); if (!h) return null; const r = h.getBoundingClientRect(); return [Math.round(r.y), Math.round(r.height)]; })(),
    challenge: /just a moment|verify you are human|cloudflare/i.test(document.body.innerText.slice(0, 400)),
    docH: document.documentElement.scrollHeight,
  }));
  await page.screenshot({ path: `${shots}/civitai-${(process.env.TAG || 'images')}-${mode}.png` });
  return info;
};
