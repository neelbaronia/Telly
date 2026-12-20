// Offline app screen regression tests. No real network or device commands.
const assert = require('node:assert/strict');
const path = require('node:path');
const {pathToFileURL} = require('node:url');
const {chromium} = require('playwright-core');
const url = pathToFileURL(path.resolve(__dirname, '../ios/Remote/remote.html')).href;
const names = {google:'Android TV', lg:'LG webOS TV', apple:'Apple TV', vizio:'VIZIO SmartCast',
  samsung:'Samsung TV',philips:'Philips TV',panasonic:'Panasonic VIERA',key:'Sony BRAVIA',request:'Sony BRAVIA'};

async function checkTouchpad(page) {
  // Real touch input exercises pointer capture and the compatibility click after a tap.
  const pad=page.locator('.pad [data-key=Confirm]');
  const box=await pad.boundingBox();
  const x=Math.round(box.x+box.width/2),y=Math.round(box.y+box.height/2);
  const session=await page.context().newCDPSession(page);
  const touch=(type,touchPoints)=>session.send('Input.dispatchTouchEvent',{type,touchPoints});
  const drag=async(dx,dy,cancel=false)=>{
    await touch('touchStart',[{x,y}]);
    await touch('touchMove',[{x:x+dx,y:y+dy}]);
    await touch(cancel?'touchCancel':'touchEnd',[]);
  };
  const keys=()=>page.evaluate(()=>window.actions.filter(a=>a.op==='tvKey').map(a=>a.key));
  const before=await keys();
  try{
    await page.touchscreen.tap(x,y);
    await drag(3,-2);
    await drag(-44,1);
    await drag(44,-2);
    await drag(2,-44);
    await drag(-1,44);
    await drag(40,0,true);
    // Mouse drags within the button also generate a click. It must not select.
    await page.mouse.move(x,y);
    await page.mouse.down();
    await page.mouse.move(x+38,y);
    await page.mouse.up();
    await page.locator('.pad [data-key=Up]').tap();
    await page.locator('main [data-key=PlayPause]').tap();
  }finally{await session.detach();}
  assert.deepEqual((await keys()).slice(before.length),
    ['Confirm','Confirm','Left','Right','Up','Down','Right','Up','PlayPause'],
    'One command per tap or swipe, none for a cancelled gesture');
  const start=(await keys()).length;
  const arrow=await page.locator('.pad [data-key=Right]').boundingBox();
  await page.mouse.move(arrow.x+arrow.width/2,arrow.y+arrow.height/2);
  await page.mouse.down();
  await page.mouse.move(x,y);
  await page.mouse.up();
  assert.deepEqual((await keys()).slice(start),['Left'],'A swipe can begin on the opposite edge arrow');
  await page.mouse.move(arrow.x+arrow.width/2,arrow.y+arrow.height/2);
  await page.mouse.down();
  await page.waitForFunction(n=>window.actions.filter(a=>a.op==='tvKey').length>=n,start+3);
  await page.mouse.up();
  const held=await keys();
  assert.ok(held.slice(start+1).every(k=>k==='Right'));
  await page.waitForTimeout(250);
  assert.deepEqual(await keys(),held,'Release must stop arrow repeats');
}

async function test(browser) {
  const page = await browser.newPage({viewport:{width:393,height:852},isMobile:true,hasTouch:true});
  const errors=[];
  page.on('pageerror',e=>errors.push(e.message));
  page.setDefaultTimeout(2500);
  await page.addInitScript(names=>{
    window.actions=[];
    window.records=JSON.parse(sessionStorage.getItem('mockLibrary')||'[]');
    const save = value=>{
      window.records=[value,...window.records.filter(row=>row.session.host!==value.session.host)];
      sessionStorage.setItem('mockLibrary',JSON.stringify(window.records));
      return value;
    };
    window.webkit={messageHandlers:{remote:{postMessage:async msg=>{
      window.actions.push(msg);
      const {host,brand,op}=msg;
      switch(op){
        case 'load': return window.records[0]||null;
        case 'list': return window.records.slice(1).map(r=>({host:r.session.host,model:r.model}));
        case 'select': return save(window.records.find(row=>row.session.host===host));
        case 'clear':
          window.records.shift();
          sessionStorage.setItem('mockLibrary',JSON.stringify(window.records));
          return window.records[0]||null;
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
  await shot('demo');
  await click('main [data-key=VolumeUp]');
  await page.locator('.pad [data-key=Confirm]').tap();
  await page.locator('main [data-key=PlayPause]').tap();
  assert.deepEqual(await page.evaluate(()=>window.actions.map(a=>a.op).filter(op=>!['load','haptic'].includes(op))),
    [],'Demo controls must stay offline');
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
  await click('main [data-key=PlayPause]');
  assert.equal((await last('brandPress')).key,'PlayPause');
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
      await shot('code');
      await field('tvCode','aaff01');
      assert.equal(await page.locator('#codeStep .cells').textContent(),'AAFF01');
      await click('#pairButton');
      assert.equal((await last('tvCode')).code,'AAFF01');
      assert.equal(await page.locator('#codeStep .cells').textContent(),'······');
    }else if(['request','vizio'].includes(type)){
      await field('pin','0123');
      await click('#pairButton');
    }
    await connected(names[type]);
    if(type==='google'){
      await page.reload();
      await page.waitForFunction(()=>document.getElementById('status').dataset.live==='yes');
      await connected(names.google);
      assert.equal((await last('tvCheck')).fingerprint,'mock');
      await shot('google');
      await checkTouchpad(page);
    }else if(!['request','key'].includes(type)){
      const toggle=type==='philips';
      assert.equal(await page.isVisible('main [data-key=PlayPause]'),toggle);
      for(const key of toggle?['PlayPause']:['Play','Pause']){
        await click('main [data-key='+key+']');
        assert.equal((await last('brandPress')).key,key);
      }
      await click('#quickGuide');
      assert.equal((await last('brandPress')).key,['philips','vizio'].includes(type)?'Display':'Guide');
    }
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
  for(const [width,height] of [[375,667],[393,852],[440,956]]){
    await page.setViewportSize({width,height});
    const overflow=await page.evaluate(()=>{
      const main=document.querySelector('main'),root=document.documentElement;
      return [main.scrollWidth-main.clientWidth,main.scrollHeight-main.clientHeight,
        root.scrollWidth-innerWidth,root.scrollHeight-innerHeight];
    });
    assert.ok(Math.max(...overflow)<=1,'Remote overflow at '+width+'x'+height+': '+overflow);
    await click('#device');
    assert.ok(await page.evaluate(()=>document.querySelector('#pair').scrollWidth<=document.querySelector('#pair').clientWidth+1));
    await click('#pair .close');
  }
  assert.deepEqual(errors,[]);
  console.log('Pairing, PINs, address validation, discovery, saved TVs, demo, touchpad, playback and portrait layout passed.');
}

(async()=>{
  const browser=await chromium.launch({channel:'chrome',headless:true});
  try{await test(browser);}finally{await browser.close();}
})().catch(error=>{console.error(error);process.exitCode=1;});
