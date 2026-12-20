// Offline app screen regression tests. No real network or device commands.
const assert = require('node:assert/strict');
const path = require('node:path');
const {pathToFileURL} = require('node:url');
const {chromium} = require('playwright-core');
const url = pathToFileURL(path.resolve(__dirname, '../ios/Remote/remote.html')).href;
const names = {google:'Android TV', lg:'LG webOS TV', apple:'Apple TV', vizio:'VIZIO SmartCast',
  samsung:'Samsung TV',philips:'Philips TV',panasonic:'Panasonic VIERA',key:'Sony BRAVIA',request:'Sony BRAVIA'};

async function test(browser) {
  const page = await browser.newPage({viewport:{width:393,height:852},isMobile:true,hasTouch:true});
  const errors=[];
  page.on('pageerror',e=>errors.push(e.message));
  page.setDefaultTimeout(2500);
  await page.addInitScript(names=>{
    window.actions=[];
    window.records=[];
    const save = value=>{
      window.records=[value,...window.records.filter(row=>row.session.host!==value.session.host)];
      return value;
    };
    window.webkit={messageHandlers:{remote:{postMessage:async msg=>{
      window.actions.push(msg);
      const {host,brand,op}=msg;
      switch(op){
        case 'load': return window.records[0]||null;
        case 'list': return window.records.slice(1).map(r=>({host:r.session.host,model:r.model}));
        case 'select': return save(window.records.find(row=>row.session.host===host));
        case 'clear': window.records.shift();return window.records[0]||null;
        case 'save': return save(msg.value);
        case 'discover': return [{brand:'apple',host:'192.168.0.75',name:'Living room',port:'49265'}];
        case 'brandStart':
          if(host==='10.0.0.99')throw Error('Access denied.');
          if(['apple','vizio'].includes(brand))return {needsPIN:true};
          break;
        case 'brandFinish': if(msg.code!=='0123')throw Error('Wrong PIN.');break;
        case 'brandCheck': return {model:names[brand]};
        case 'tvCode': case 'tvCheck': return {model:names.google,fingerprint:'mock'};
        case 'request':
          if(msg.path==='/sony/accessControl'&&!msg.headers.Authorization)return {status:401,body:''};
          return {status:200,cookie:'auth=example;',body:JSON.stringify({result:[{model:'Sony BRAVIA'}]})};
        default: return {};
      }
      return save({session:{host,brand},id:brand,model:names[brand]});
    }}}};
  },names);
  await page.goto(url);
  const shot=async name=>{if(process.env.TELLY_PREVIEW)await page.screenshot({path:path.join(process.env.TELLY_PREVIEW,name+'.png')});};
  const click=async id=>page.locator(id).click();
  const field=async (id,text)=>page.fill('#'+id,text);
  const text=id=>page.locator('#'+id).textContent();
  const last=op=>page.evaluate(op=>window.actions.filter(a=>a.op===op).at(-1),op);
  const connected=async name=>{
    await page.waitForSelector('#pair',{state:'hidden'});
    assert.equal(await text('status'),'Connected');
    assert.equal(await text('name'),name);
  };
  await shot('remote');
  await click('#device');
  await shot('setup');
  await click('#demo');
  await click('main [data-key=VolumeUp]');
  assert.equal(await last('brandPress'),undefined);
  await click('#device');
  await click('#device');
  await click('[data-tv=lg]');
  await field('ip','203.0.113.1');
  await click('#pairButton');
  assert.equal(await last('brandStart'),undefined);
  await field('ip','10.0.0.99');
  await click('#pairButton');
  assert.equal(await text('error'),'Access denied.');
  await click('#find');
  await click('#candidates button');
  await click('#pairButton');
  assert.equal((await last('brandStart')).port,49265);
  await field('pin','0123');
  await click('#pairButton');
  await connected('Apple TV');
  await shot('apple');
  await click('[data-key=ControlCenter]');
  assert.equal((await last('brandPress')).key,'ControlCenter');
  assert.equal(await page.isVisible('#more'),false);
  let n=2;
  for(const type of ['lg','samsung','vizio','google','request','key','philips','panasonic']){
    await click('#device');
    const legacy=['request','key','philips','panasonic'].includes(type);
    await click('[data-tv='+(legacy?'legacy':type)+']');
    if(legacy)await page.selectOption('#legacy',type);
    await field('ip','192.168.0.'+(n++));
    if(type==='key')await field('key','example-key');
    await click('#pairButton');
    if(type==='google'){
      await field('tvCode','aaff01');
      await click('#pairButton');
      assert.equal((await last('tvCode')).code,'AAFF01');
    }else if(['request','vizio'].includes(type)){
      await field('pin','0123');
      await click('#pairButton');
    }
    await connected(names[type]);
    await click('[data-key=Return]');
    if(type==='google')assert.equal((await last('tvKey')).key,'Return');
    if(!['request','key','google'].includes(type))assert.equal((await last('brandPress')).brand,type);
  }
  await click('#device');
  await click('#savedTVs button:last-child');
  await connected('Apple TV');
  await click('#device');
  await click('#forget');await click('#forget');
  await connected(names.panasonic);
  for(const [width,height] of [[375,667],[440,956]]){
    await page.setViewportSize({width,height});
    await click('#device');
    assert.ok(await page.evaluate(()=>document.querySelector('#pair').scrollWidth<=document.querySelector('#pair').clientWidth+1));
    await click('#pair .close');
  }
  assert.deepEqual(errors,[]);
  console.log('Pairing screens, PINs, private addresses, discovery, saved TVs, demo and device controls passed.');
}

(async()=>{
  const browser=await chromium.launch({channel:'chrome',headless:true});
  try{await test(browser);}finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
