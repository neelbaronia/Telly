// Run on macOS with Google Chrome and playwright-core installed. Pass the directory
// of original iPhone captures, with medium/ captures, as the first argument.
// This tool never connects to a TV, touches Keychain, or reads device settings.
const { chromium } = require('playwright-core');
const fs = require('node:fs');
const path = require('node:path');
const { pathToFileURL } = require('node:url');
const assert = require('node:assert/strict');

const source = process.argv[2];
assert(source, 'Usage: node release/store/screenshots.cjs path/to/originals [preview.png]');
const out = path.resolve(__dirname, 'screenshots');
const app = pathToFileURL(path.resolve(__dirname, '../../ios/Remote/remote.html')).href;
const asImage = buffer => 'data:image/png;base64,' + buffer.toString('base64');
const presentations = [
  ['01-remote', 'No ads.<br>No paywall.', 'dark', '01-remote.png'],
  ['02-touchpad', 'Swipe.<br>Tap. Play.', 'light', 'touchpad'],
  ['03-pair', 'Pair over<br>Wi-Fi.', 'sun', '02-setup.png'],
  ['04-switch', 'Switch rooms<br>in a tap.', 'dark', 'switcher'],
  ['05-keypad', 'Jump to a<br>channel.', 'light', '03-keypad.png']
];

// Capture the shipped UI for interactions not shown in the original files.
// The only fixture changes the native bridge responses, as in Tests/interface.cjs.
async function interactions(browser) {
  const page = await browser.newPage({
    viewport:{width:349,height:752}, deviceScaleFactor:4, isMobile:true,
    hasTouch:true, reducedMotion:'reduce'
  });
  page.setDefaultTimeout(4500);
  await page.addInitScript(() => {
    const current = {model:'Demo TV',session:{host:'10.0.0.21',fingerprint:'mock'}};
    window.webkit = {messageHandlers:{remote:{postMessage: async ({op}) => {
      if (op === 'load' || op === 'tvCheck') return current;
      if (op === 'list') return [
        {model:'Living Room',host:'10.0.0.22'},
        {model:'Bedroom',host:'10.0.0.23'}
      ];
      if (op !== 'haptic') throw Error('Unexpected operation ' + op);
    }}}};
  });
  await page.goto(app);
  await page.waitForSelector('#status[data-live=yes]');
  const sprite = await page.locator('header .sprite').evaluate(el => el.outerHTML);
  await page.locator('#device').tap();
  await page.waitForSelector('#savedTVs button');
  assert.equal(await page.locator('#savedTVs button').count(), 2);
  await page.evaluate(() => document.fonts.ready);
  const switcher = await page.screenshot();
  await page.setViewportSize({width:375,height:946});
  await page.locator('#demo').tap();
  await page.locator('main [data-key=PlayPause]').tap();
  await page.locator('main [data-key=PlayPause]').tap();
  const {x,y,width,height} = await page.locator('.pad').boundingBox();
  const startX = x + width / 2, startY = y + height / 2;
  await page.mouse.move(startX, startY);
  await page.mouse.down();
  await page.mouse.move(startX + 52, startY - 12);
  await page.waitForSelector('.pad.tracking');
  const top = (await page.locator('#device').boundingBox()).y - 20;
  const key = await page.locator('.playback').boundingBox();
  const touchpad = await page.screenshot({
    clip:{x:0,y:top,width:375,height:key.y + key.height + 25 - top}
  });
  await page.mouse.up();
  await page.close();
  return {sprite, touchpad, switcher};
}

const css = `
*{box-sizing:border-box}
body{margin:0}
main{--ink:#27192d;--orange:#ff8236;--paper:#ffebcc;--yellow:#ffed80;
     width:1320px;height:2868px;position:relative;overflow:hidden;
     background:var(--base);color:var(--text);transform-origin:top left}
.dark{--base:var(--ink);--text:var(--paper);--accent:var(--orange)}
.light{--base:var(--paper);--text:var(--ink);--accent:#e46122}
.sun{--base:var(--yellow);--text:var(--ink);--accent:var(--ink)}
header{position:absolute;top:95px;left:0;width:100%;height:94px;display:flex;
       justify-content:center;align-items:center;color:var(--accent);gap:32px}
header:before,header:after{content:"";width:155px;height:45px;
  background:repeating-linear-gradient(to bottom,currentColor 0 9px,transparent 9px 18px)}
.sprite{width:103px;--face:var(--base)}
h1{margin:0;position:absolute;top:242px;width:100%;text-align:center;
   font:810 196px/.975 -apple-system,BlinkMacSystemFont,'Helvetica Neue',sans-serif;
   letter-spacing:-.028em;word-spacing:.07em;padding-right:.055em}
.frame{position:absolute;left:50%;transform:translateX(-50%);overflow:hidden;
       border-radius:138px;box-shadow:0 0 0 24px var(--ink),0 0 0 28px #9b827c}
img{display:block;width:100%}
.remote .frame{width:920px;top:762px}
.pair .frame{width:1090px;top:771px}
.switch h1{font-size:165px;line-height:1.04}
.switch .frame{top:763px;width:1158px;border-radius:80px}
.switch img{padding-top:32px;background:var(--orange)}
.keypad .frame{width:1100px;bottom:96px;border-radius:90px}
.keypad img{margin-top:-372px}
.touchpad .frame{width:1180px;top:757px;border-radius:90px}

`;

async function render(browser) {
  const assets = await interactions(browser);
  const page = await browser.newPage();
  for (const [size,width,height] of [['',1320,2868],['medium',1206,2622]]) {
    fs.mkdirSync(path.join(out,size), {recursive:true});
    await page.setViewportSize({width,height});
    for (const [id,text,palette,file] of presentations) {
      const buffer = assets[file] || fs.readFileSync(path.join(source,size,file));
      const image = asImage(buffer);
      const scale = 'scale(' + width/1320 + ',' + height/2868 + ')';
      await page.setContent(`<!doctype html><style>${css}</style>
        <main class="${palette} ${id.slice(3)}" style="transform:${scale}">
          <header>${assets.sprite}</header><h1>${text}</h1>
          <div class="frame"><img src="${image}"></div>
        </main>`);
      await page.evaluate(() => document.images[0].decode());
      const lines = await page.locator('h1').evaluate(h => h.clientHeight / parseFloat(getComputedStyle(h).lineHeight));
      assert(Math.abs(lines - 2) < 0.01, 'Headline overflow ' + id);
      const png = await page.screenshot({path:path.join(out,size,id+'.png')});
      assert.equal(png.readUInt32BE(16),width);
      assert.equal(png.readUInt32BE(20),height);
      assert.equal(png[25],2,'Expected opaque RGB');
    }
  }
  if (process.argv[3]) {
    const previews = presentations.map(([id]) => asImage(fs.readFileSync(path.join(out,id+'.png'))));
    await page.setViewportSize({width:1704,height:736});
    await page.setContent(`<!doctype html><style>
      body{margin:0;display:flex;background:#fff;gap:11px;padding:5px}
      img{width:330px;height:717px;border-radius:22px}
      </style>${previews.map(src => '<img src="'+src+'">').join('')}`);
    await page.screenshot({path:process.argv[3]});
  }
}
(async () => {
  const browser = await chromium.launch({channel:'chrome',headless:true,args:['--disable-gpu']});
  try { await render(browser); } finally { await browser.close(); }
})().catch(error => { console.error(error); process.exitCode=1; });
