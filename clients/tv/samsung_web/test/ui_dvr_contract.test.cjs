'use strict';

const test=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs');
const path=require('node:path');
const vm=require('node:vm');
const acorn=require('acorn');

const source=fs.readFileSync(path.join(__dirname,'../ui/app.js'),'utf8');
const declarations=acorn.parse(source,{ecmaVersion:2022}).body[0].expression.callee.body.body;
const names=['startRecording','scheduleProgramme','loadRecordings','renderRecordings','stopRecording','cancelScheduledRecording',
  'removeRecording','confirmRecordingRemoval','playRecording','recordingStatus','recordingBytes','recordingTime'];
const handlers=declarations.filter(node=>node.type==='FunctionDeclaration'&&names.includes(node.id.name))
  .map(node=>source.slice(node.start,node.end)).join('\n');

function harness(onQuery) {
  const calls=[],nodes=new Map(),dialogs=[];
  class Node {
    constructor(id,tag='div',className='') { this.children=[]; this.attributes={}; this.events={}; this.hidden=false; this.disabled=false; this.className=className; this.tagName=tag; this._text=''; this.parentNode=null; this.id=id; }
    set id(value) { this._id=value; if(value) nodes.set(value,this); }
    get id() { return this._id; }
    get textContent() { return this._text+this.children.map(child=>child.textContent).join(''); }
    set textContent(value) { this._text=String(value); this.children=[]; }
    setAttribute(name,value) { this.attributes[name]=String(value); }
    getAttribute(name) { return this.attributes[name] ?? null; }
    addEventListener(name,action) { (this.events[name]||(this.events[name]=[])).push(action); }
    appendChild(child) { if(child.parentNode)child.parentNode.removeChild(child); this.children.push(child); child.parentNode=this; return child; }
    removeChild(child) { this.children.splice(this.children.indexOf(child),1); child.parentNode=null; }
    contains(target) { return this===target||this.children.some(child=>child.contains(target)); }
    querySelector(selector) { return this.querySelectorAll(selector)[0]||null; }
    querySelectorAll(selector) { const klass=/^\.([\w-]+)/.exec(selector); const all=[]; const walk=n=>n.children.forEach(child=>{if(!klass||child.className.split(' ').includes(klass[1]))all.push(child);walk(child);}); walk(this); return all; }
    click() { if(this.disabled)return; return this._click&&this._click(); }
  }
  ['recordings-list','recordings-schedules','recordings-quota','recordings-status','recordings-retry','recordings-empty'].forEach(id=>new Node(id));
  const view={source:{id:'fixture-source'},screen:'recordings',recordingRequest:0,recordings:[],schedules:[],recordingQuota:null};
  const env={view,calls,dialogs,Promise,Date,Math,Number,String,Object,JSON,uiLanguage:'en',
    document:{activeElement:null},
    byId:id=>nodes.get(id),
    array:value=>Array.isArray(value)?value:[],
    t:(value,args)=>String(value).replace(/\{(\w+)\}/g,(_,key)=>args[key]),
    text:(target,value)=>{target.textContent=String(value);},
    element:(tag,className,value)=>Object.assign(new Node('',tag,className),{textContent:value==null?'':String(value)}),
    button(label,className,action){const node=new Node('','button',className);node.textContent=label;node.setAttribute('data-nav','');node._click=action;return node;},
    clear(parent){[...parent.children].forEach(child=>parent.removeChild(child));},
    focus(node){env.document.activeElement=node;},
    cap:name=>name==='recording',
    status:value=>calls.push(['status',value]),
    updateRecordingControls(){calls.push(['recordingControls',view.recordingActive]);},
    updatePlayerTimeline(){},
    message:error=>error.message,
    report:error=>calls.push(['report',error.message]),
    query(action,args){calls.push([action,structuredClone(args)]);return onQuery?actionResult(onQuery(action,args)):Promise.resolve();},
    playContent(args){calls.push(['play',structuredClone(args)]);},
    dialog(title){const body=new Node(''),error=new Node(''),actions=new Node(''),node=new Node('');const record={title,body,error,actions,node,closed:false};dialogs.push(record);return record;},
    dialogButton(record,label,action){const node=env.button(label,'button',action);record.actions.appendChild(node);return node;},
    closeDialog(_restore,record){record.closed=true;dialogs.splice(dialogs.indexOf(record),1);},
  };
  function actionResult(result) { return result instanceof Promise?result:Promise.resolve(result); }
  vm.createContext(env);vm.runInContext(handlers,env);
  return {env,view,calls,nodes,dialogs,settle:()=>new Promise(resolve=>setImmediate(resolve))};
}

test('recording starts with the selected source and channel identity',async()=>{
  const kit=harness(()=>({status:'recording'}));
  kit.view.screen='catalog';
  await kit.env.startRecording({id:'channel-7',name:'Channel Seven'});
  assert.deepEqual(kit.calls.find(row=>row[0]==='dvr.start'),['dvr.start',{sourceId:'fixture-source',channelId:'channel-7',title:'Channel Seven'}]);
  assert.ok(kit.calls.some(row=>row[0]==='status'&&row[1]==='Recording started.'));
  assert.equal(kit.view.recordingActive,true);
});

test('EPG schedule carries numeric programme bounds and optional weekly day',async()=>{
  const kit=harness(()=>({scheduled:true}));
  kit.view.screen='catalog';
  const channel={id:'channel-7',name:'Channel Seven'},programme={title:'Evening news',start:'2026-12-07T18:00:00.000Z',stop:'2026-12-07T18:30:00.000Z'};
  await kit.env.scheduleProgramme(channel,programme,false);
  assert.deepEqual(kit.calls.find(row=>row[0]==='dvr.schedule'),['dvr.schedule',{
    sourceId:'fixture-source',channelId:'channel-7',title:'Evening news',startAt:Date.parse(programme.start),endAt:Date.parse(programme.stop)
  }]);
  kit.calls.length=0; await kit.env.scheduleProgramme(channel,programme,true);
  assert.deepEqual(kit.calls.find(row=>row[0]==='dvr.schedule'),['dvr.schedule',{
    sourceId:'fixture-source',channelId:'channel-7',title:'Evening news',startAt:Date.parse(programme.start),endAt:Date.parse(programme.stop),repeat:[new Date(programme.start).getDay()]
  }]);
});

test('recording library renders returned status, schedule, and quota',async()=>{
  const fixture={recordings:[{id:'rec-1',title:'Nightly news',status:'recording',startedAt:'2026-12-04T20:00:00Z',bytes:1048576,duration:60}],
    schedules:[{id:'sch-1',title:'Morning show',status:'scheduled',startAt:'2026-12-07T08:00:00Z',endAt:'2026-12-07T09:00:00Z'}],quota:{usedBytes:1048576,limitBytes:2097152}};
  const kit=harness(action=>action==='dvr.list'?fixture:undefined);
  await kit.env.loadRecordings();
  const saved=kit.nodes.get('recordings-list'),scheduled=kit.nodes.get('recordings-schedules');
  assert.match(saved.textContent,/Nightly news/); assert.match(saved.textContent,/Recording/); assert.match(saved.textContent,/1 MB/);
  assert.equal(saved.querySelector('.recording-row-title').disabled,true);
  assert.match(scheduled.textContent,/Morning show/); assert.match(scheduled.textContent,/Scheduled/);
  assert.equal(kit.nodes.get('recordings-quota').textContent,'Storage used: 1 MB / 2 MB');
  assert.ok(kit.calls.some(row=>row[0]==='dvr.list'));
});

test('deleting a recording waits for the confirmation action',async()=>{
  const kit=harness(()=>({recordings:[],schedules:[],quota:{usedBytes:0,limitBytes:100}}));
  kit.env.removeRecording({id:'rec-1',title:'Nightly news'});
  assert.equal(kit.calls.some(row=>row[0]==='dvr.remove'),false);
  const record=kit.dialogs.at(-1),confirm=record.actions.children.find(node=>node.textContent==='Delete recording');
  assert.ok(confirm); confirm.click(); await kit.settle();
  assert.deepEqual(kit.calls.find(row=>row[0]==='dvr.remove'),['dvr.remove',{id:'rec-1'}]);
});

test('stopping an active recording refreshes the library',async()=>{
  const kit=harness(action=>action==='dvr.list'?{recordings:[],schedules:[],quota:{usedBytes:0,limitBytes:100}}:undefined);
  await kit.env.stopRecording('rec-1');
  assert.deepEqual(kit.calls.find(row=>row[0]==='dvr.stop'),['dvr.stop',{id:'rec-1'}]);
  assert.equal(kit.calls.filter(row=>row[0]==='dvr.list').length,1);
});

test('recording playback keeps the local recording id for the native player',()=>{
  const kit=harness();
  kit.env.playRecording({id:'rec-1',title:'Nightly news'});
  assert.deepEqual(kit.calls.find(row=>row[0]==='play'),['play',{
    item:{id:'rec-1',title:'Nightly news',kind:'movie'},sourceId:'fixture-source',recordingId:'rec-1'
  }]);
});
