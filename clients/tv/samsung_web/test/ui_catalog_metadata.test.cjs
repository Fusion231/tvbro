'use strict';
const test = require('node:test');
const assert = require('node:assert/strict');
const fs = require('node:fs');
const path = require('node:path');
const vm = require('node:vm');
const acorn = require('acorn');

const source = fs.readFileSync(path.join(__dirname,'../ui/app.js'),'utf8');
const declarations = acorn.parse(source,{ecmaVersion:2022}).body[0].expression.callee.body.body;
const handlers = declarations.filter(node=>node.type==='FunctionDeclaration' &&
  ['enrichMediaCards','renderMediaCard','moveSeries','resetMediaMetadata','rememberMediaMetadata','pumpMediaEnrichment',
    'openEntry','contentArgs','contextFor'].includes(node.id.name)).map(node=>source.slice(node.start,node.end)).join('\n');

function harness() {
  const pending=[], calls=[];
  const env={Object,JSON,view:{screen:'media',mediaRequest:1,source:{id:'source'},profile:{id:'profile'}},
    mediaMetadataRequest:null,mediaMetadataSource:null,mediaMetadataProfile:null,mediaMetadata:Object.create(null),mediaMetadataOrder:[],mediaEnrichmentQueue:[],
    mediaEnrichmentActive:false,mediaEnrichmentBlocked:false,detailsStart:null,dialogs:[],seriesList:null,array:value=>value,
    status(){},report(){},t:value=>value,
    query(action,args){let resolve,reject;const promise=new Promise((done,fail)=>{resolve=done;reject=fail;});calls.push({action,args});pending.push({action,args,resolve,reject});return promise;},
    clear(node){node.children=[];},
    image(url,style,node){node.children.push({url});},
    element(tag,style,value){return {style,value};}
  };
  vm.createContext(env);vm.runInContext(handlers,env);
  const item={id:'series',kind:'series',title:'PL - Show',poster:'https://images.test/actor.jpg'};
  const node={parentNode:{},children:[],appendChild(child){this.children.push(child);}};
  return {env,calls,pending,item,node,finish:items=>pending[0].resolve(items),fail:(index,error)=>pending[index].reject(error),settle:()=>new Promise(resolve=>setImmediate(resolve))};
}

test('catalog artwork updates in place without waiting to show cards or losing focus',async()=>{
  const h=harness();
  h.env.enrichMediaCards([{item:h.item,node:h.node}]);
  h.env.enrichMediaCards([{item:h.item,node:h.node}]);
  assert.equal(h.calls.length,1,'virtualization must not repeat the same lookup');
  assert.equal(h.calls[0].action,'media.enrich');
  h.finish([{...h.item,title:'Show',poster:'https://images.test/poster.jpg',description:'Synopsis'}]);await h.settle();
  assert.equal(h.item.poster,'https://images.test/poster.jpg');
  assert.equal(h.item.description,'Synopsis');
  assert.equal(h.node.children[0].url,'https://images.test/poster.jpg');
  assert.equal(h.node.children[1].value,'Show');
});

test('queued enrichment follows the latest mounted window',async()=>{
  const h=harness(), cards=Array.from({length:65},(_,id)=>({item:{...h.item,id:String(id)},node:{...h.node,children:[]}}));
  h.env.enrichMediaCards(cards.slice(0,48));
  h.env.enrichMediaCards(cards.slice(48));
  assert.equal(h.pending.length,1,'only one batch may be in flight');
  h.pending[0].resolve(h.pending[0].args.items);await h.settle();
  assert.equal(h.pending.length,2);
  assert.deepEqual(Array.from(h.pending[1].args.items,item=>item.id),['48','49','50','51'],
    'offscreen items from the old window must not delay the current cards');
});

test('details pause background enrichment and the current window can resume afterward',async()=>{
  const h=harness(), cards=Array.from({length:8},(_,id)=>({item:{...h.item,id:String(id)},node:{...h.node,children:[]}}));
  h.env.enrichMediaCards(cards);
  h.env.detailsStart={key:'opened-detail'};
  h.finish(h.pending[0].args.items);await h.settle();
  assert.equal(h.pending.length,1,'details must not wait behind queued background batches');
  h.env.detailsStart=null;
  h.env.enrichMediaCards(cards);
  assert.equal(h.pending.length,2,'queued cards remain eligible after details close');
  assert.deepEqual(Array.from(h.pending[1].args.items,item=>item.id),['4','5','6','7']);
});

test('a failed stale batch leaves newer work queued and retryable without an automatic retry loop',async()=>{
  const h=harness(), cards=Array.from({length:65},(_,id)=>({item:{...h.item,id:String(id)},node:{...h.node,children:[]}}));
  h.env.enrichMediaCards(cards.slice(0,48));
  h.env.enrichMediaCards(cards.slice(48));
  h.fail(0,new Error('metadata unavailable'));await h.settle();
  assert.equal(h.pending.length,1,'a failed request must not drain the queue automatically');
  assert.equal(h.env.mediaMetadata['["series","0"]'].status,'failed','failed cards remain retryable');
  assert.equal(h.env.mediaMetadata['["series","48"]'].status,'queued','newer unsent items stay eligible');
  h.env.enrichMediaCards(cards.slice(48));
  assert.equal(h.pending.length,2,'the current window can retry on its next render');
  assert.deepEqual(Array.from(h.pending[1].args.items,item=>item.id),['48','49','50','51']);
  h.env.enrichMediaCards(cards.slice(0,4));
  h.pending[1].resolve(h.pending[1].args.items);await h.settle();
  assert.equal(h.pending.length,3,'failed cards can retry after they return to the window');
  assert.deepEqual(Array.from(h.pending[2].args.items,item=>item.id),['0','1','2','3']);
});

test('a failed details request pauses enrichment until the retry dialog closes',async()=>{
  const h=harness(), cards=Array.from({length:8},(_,id)=>({item:{...h.item,id:String(id)},node:{...h.node,children:[]}}));
  h.env.enrichMediaCards(cards);
  h.env.showDetails=(_item,_source,_original,pending)=>{
    h.env.dialogs.push({});
    pending.catch(()=>{});
  };
  const details=h.env.openEntry({item:{id:'opened',kind:'series',title:'Opened'},sourceId:'source'});
  await h.settle();
  h.finish(h.pending[0].args.items);await h.settle();
  assert.equal(h.pending.length,2,'the opened details request runs ahead of later batches');
  h.fail(1,new Error('details unavailable'));
  await details;await h.settle();
  assert.equal(h.pending.length,2,'the failed details sheet is still open');
  h.env.dialogs.pop();
  h.env.pumpMediaEnrichment();await h.settle();
  assert.equal(h.pending.length,3,'queued cards resume after closing the sheet');
  assert.deepEqual(Array.from(h.pending[2].args.items,item=>item.id),['4','5','6','7']);
});

test('completed metadata cache retains only a bounded set of catalog keys',async()=>{
  const h=harness();
  for(let id=0;id<140;id++) {
    const item={...h.item,id:String(id)}, node={...h.node,children:[]};
    h.env.enrichMediaCards([{item,node}]);
    const call=h.pending[h.pending.length-1];call.resolve([item]);await h.settle();
  }
  assert.ok(Object.keys(h.env.mediaMetadata).length<=128,'old completed IDs must age out of the UI cache');
});

test('failed metadata cache also retains only a bounded set of catalog keys',async()=>{
  const h=harness();
  for(let id=0;id<140;id++) {
    const item={...h.item,id:String(id)}, node={...h.node,children:[]};
    h.env.enrichMediaCards([{item,node}]);
    h.fail(h.pending.length-1,new Error('metadata unavailable'));await h.settle();
  }
  assert.ok(Object.keys(h.env.mediaMetadata).length<=128,'failed keys must not accumulate while scrolling');
});

test('a remounted visible card receives its pending metadata result',async()=>{
  const h=harness();h.env.enrichMediaCards([{item:h.item,node:h.node}]);
  h.node.parentNode=null;
  const remounted={...h.node,parentNode:{},children:[]};
  h.env.enrichMediaCards([{item:h.item,node:remounted}]);
  h.finish([{...h.item,poster:'https://images.test/poster.jpg'}]);await h.settle();
  assert.equal(h.calls.length,1);
  assert.equal(remounted.children[0]?.url,'https://images.test/poster.jpg');
});

test('a remounted card and its earlier item object both receive the metadata result',async()=>{
  const h=harness(), original={...h.item}, current={...original};
  h.env.enrichMediaCards([{item:original,node:h.node}]);
  h.node.parentNode=null;
  const remounted={...h.node,parentNode:{},children:[]};
  h.env.enrichMediaCards([{item:current,node:remounted}]);
  h.finish([{...original,poster:'https://images.test/poster.jpg'}]);await h.settle();
  assert.equal(original.poster,'https://images.test/poster.jpg');
  assert.equal(current.poster,'https://images.test/poster.jpg');
  assert.equal(remounted.children[0]?.url,'https://images.test/poster.jpg');
});

test('artwork-only enrichment leaves the layout of a large series catalogue cached',async()=>{
  const h=harness(), window={};let scheduled=0;
  h.item.year=2025;
  h.env.seriesList={layout:{count:10000},window};
  h.env.scheduleSeriesScroll=()=>scheduled++;
  h.env.enrichMediaCards([{item:h.item,node:h.node,seriesIndex:9001}]);
  h.finish([{id:h.item.id,kind:h.item.kind,poster:'https://images.test/poster.jpg'}]);await h.settle();
  assert.equal(h.env.seriesList.layout.count,10000);
  assert.equal(h.env.seriesList.window,window);
  assert.equal(scheduled,0);
  assert.equal(h.item.year,2025);
});

test('new year or rating only invalidates series layout from the earliest changed card',async()=>{
  const h=harness(), other={...h.item,id:'other'};let scheduled=0;
  h.env.seriesList={layout:{count:10000},window:{}};
  h.env.scheduleSeriesScroll=()=>scheduled++;
  h.env.enrichMediaCards([{item:h.item,node:h.node,seriesIndex:9011},{item:other,node:h.node,seriesIndex:9001}]);
  h.finish([{...h.item,year:2026},{...other,rating:8}]);await h.settle();
  assert.equal(h.env.seriesList.layout.count,9001);
  assert.equal(h.env.seriesList.window,null);
  assert.equal(scheduled,1);
});

test('remote navigation remains usable between enrichment and the next layout paint',async()=>{
  const h=harness(), target={};let rendered=false,focused;
  Object.assign(h.env,{dialogs:[],seriesCurrent:()=>true,scheduleSeriesScroll(){},
    seriesList:{layout:{columns:3,count:6},items:Array(6)},
    seriesNode:index=>rendered&&index===3?target:null,
    renderSeriesWindow(){rendered=true;},focus:node=>{focused=node;}});
  h.env.enrichMediaCards([{item:h.item,node:h.node}]);
  h.finish([{...h.item,poster:'https://images.test/poster.jpg'}]);await h.settle();
  assert.equal(h.env.moveSeries(40,{getAttribute:()=> '0'}),true);
  assert.equal(focused,target);
});

for(const changed of ['request','source','profile','screen']) {
  test('late catalog enrichment cannot repaint after '+changed+' changes',async()=>{
    const h=harness();h.env.enrichMediaCards([{item:h.item,node:h.node}]);
    if(changed==='request')h.env.view.mediaRequest++;
    if(changed==='source')h.env.view.source={id:'other'};
    if(changed==='profile')h.env.view.profile={id:'other'};
    if(changed==='screen')h.env.view.screen='home';
    h.finish([{...h.item,poster:'https://images.test/poster.jpg'}]);await h.settle();
    assert.equal(h.item.poster,'https://images.test/actor.jpg');
    assert.equal(h.node.children.length,0);
  });
}
