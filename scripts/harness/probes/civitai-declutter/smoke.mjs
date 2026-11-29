// Does the page load signed out, what does the script mark, and how does it look? Stock vs script.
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
