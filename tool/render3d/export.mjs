// Cuts the renders in out/ into every logo file that ships: the iOS app icon,
// the launch screen (native and Flutter, from the same pixels) and the web
// icons. Run `npm run render` first.
//
// When the logo changes, change the web folder name too (WEB below, index.html
// and manifest.json): browsers and Cloudflare keep an icon by its URL.
import fs from 'node:fs'; import path from 'node:path'; import { fileURLToPath } from 'node:url';
import sharp from 'sharp'; import puppeteer from 'puppeteer-core'; import { CHROME } from './render.mjs';

const here = path.dirname(fileURLToPath(import.meta.url)), root = path.join(here, '../..');
const WEB = 'icons/vortex';
const src = (n) => path.join(here, 'out', `${n}.png`);
const dest = (p) => { const f = path.join(root, p); fs.mkdirSync(path.dirname(f), { recursive: true }); return f; };
const png = { compressionLevel: 9, effort: 10 };

// iOS wants 1024 square, RGB, no alpha. The median takes out render speckle.
const ios = 'ios/Runner/Assets.xcassets/AppIcon.appiconset';
for (const [name, file] of [['icon', 'AppIcon'], ['iconDark', 'AppIcon-Dark']]) {
  await sharp(src(name)).flatten({ background: '#0C0D0F' }).median(3).png(png).toFile(dest(`${ios}/${file}.png`));
}
// Tinted must be pure grey, still stored as RGB.
const grey = await sharp(src('iconTinted')).flatten({ background: '#000' }).median(3).greyscale().toColourspace('b-w').raw().toBuffer({ resolveWithObject: true });
const rgb = Buffer.alloc(grey.info.width * grey.info.height * 3);
for (let i = 0; i < rgb.length; i++) rgb[i] = grey.data[Math.floor(i / 3) * grey.info.channels];
await sharp(rgb, { raw: { width: grey.info.width, height: grey.info.height, channels: 3 } }).png(png).toFile(dest(`${ios}/AppIcon-Tinted.png`));

// The launch lockup: mark, wordmark and the empty loading track, in points.
// lib/ui/screens/launch_screen.dart runs the red along the track, so W, H and
// TRACK are repeated there.
const W = 200, H = 208, MARK = 128, TRACK = { w: 120, h: 3, y: 204 };
const data = (type, file) => `data:${type};base64,${fs.readFileSync(file).toString('base64')}`;
const browser = await puppeteer.launch({ executablePath: CHROME, headless: true });
try {
  const page = await browser.newPage();
  await page.setContent(`<style>
    @font-face { font-family: Board; src: url(${data('font/ttf', path.join(root, 'assets/fonts/barlow/BarlowCondensed-SemiBold.ttf'))}); }
    body { margin: 0; width: ${W}px; height: ${H}px; position: relative; }
    body > * { position: absolute; }
    img { left: ${(W - MARK) / 2}px; top: 0; width: ${MARK}px; height: ${MARK}px; }
    p { margin: 0; left: 0; width: 100%; top: 150px; font: 26px/32px Board; letter-spacing: .16em; text-indent: .16em; text-align: center; color: #F5F6F7; }
    i { left: ${(W - TRACK.w) / 2}px; top: ${TRACK.y}px; width: ${TRACK.w}px; height: ${TRACK.h}px; border-radius: ${TRACK.h / 2}px; background: #2E3238; }
  </style><img src="${data('image/png', src('mark'))}"><p>VEX VORTEX</p><i></i>`);
  await page.evaluate(async () => { await document.images[0].decode(); await document.fonts.ready; });
  if (!await page.evaluate(() => document.fonts.check('26px Board'))) throw new Error('the wordmark font did not load');
  for (const scale of [1, 2, 3]) {
    await page.setViewport({ width: W, height: H, deviceScaleFactor: scale });
    const image = await sharp(await page.screenshot({ omitBackground: true })).png(png).toBuffer();
    fs.writeFileSync(dest(`ios/Runner/Assets.xcassets/LaunchMark.imageset/LaunchMark${scale > 1 ? `@${scale}x` : ''}.png`), image);
    fs.writeFileSync(dest(`assets/branding/${scale > 1 ? `${scale}.0x/` : ''}launch_mark.png`), image);
  }
} finally { await browser.close(); }

// Web.
const web = (name, size, file) => sharp(src(name)).resize(size).png(png).toFile(dest(`web/${file}`));
const solid = (name, size, file) => sharp(src(name)).flatten({ background: '#0C0D0F' }).resize(size).png(png).toFile(dest(`web/${file}`));
await Promise.all([
  web('tile', 192, `${WEB}/Icon-192.png`), web('tile', 512, `${WEB}/Icon-512.png`),
  solid('maskable', 192, `${WEB}/Icon-maskable-192.png`), solid('maskable', 512, `${WEB}/Icon-maskable-512.png`),
  solid('icon', 180, `${WEB}/apple-touch-icon.png`),
  web('mark', 384, `${WEB}/splash-mark.png`), web('mark', 64, 'favicon-vortex.png'),
]);
console.log('wrote the app icons, the launch screen and the web icons');
