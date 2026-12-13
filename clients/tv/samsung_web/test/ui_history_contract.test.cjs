'use strict';

const test=require('node:test');
const assert=require('node:assert/strict');
const fs=require('node:fs');
const path=require('node:path');
const vm=require('node:vm');
const acorn=require('acorn');

const source=fs.readFileSync(path.join(__dirname,'../ui/app.js'),'utf8');
const declarations=acorn.parse(source,{ecmaVersion:2022}).body[0].expression.callee.body.body;
const names=['renderHistory','renderHomeHistory','pageHistory','moveHomeHistory'];
const handlers=declarations.filter(node=>node.type==='FunctionDeclaration'&&names.includes(node.id.name))
  .map(node=>source.slice(node.start,node.end)).join('\n');

function harness(entries) {
  const nodes=new Map();
  class Node {
    constructor(id) { this.children=[]; this.attributes={}; this.hidden=false; this.disabled=false; this._text=''; this.parentNode=null; this.id=id; }
    set id(value) { this._id=value; if (value) nodes.set(value,this); }
    get id() { return this._id; }
    get textContent() { return this._text+this.children.map(child=>child.textContent).join(''); }
    set textContent(value) { this._text=String(value); this.children=[]; }
    setAttribute(name,value) { this.attributes[name]=String(value); }
    getAttribute(name) { return this.attributes[name] ?? null; }
    appendChild(child) { if (child.parentNode) child.parentNode.removeChild(child); this.children.push(child); child.parentNode=this; return child; }
    removeChild(child) { this.children.splice(this.children.indexOf(child),1); child.parentNode=null; }
    contains(target) { return this===target||this.children.some(child=>child.contains(target)); }
    querySelector(selector) { return this.children.find(child=>selector==='button'&&child.tagName==='button')||null; }
  }
  const view={screen:'home',history:entries,historyPage:0,player:false};
  const env={view,dialogs:[],pageSize:80,homeHistoryPageSize:12,byId:id=>nodes.get(id),
    array:value=>Array.isArray(value)?value:[],
    clear(parent) { [...parent.children].forEach(child=>parent.removeChild(child)); },
    text(target,value) { target.textContent=String(value); },
    t(value,args) { return value.replace(/\{(\w+)\}/g,(_,key)=>args[key]); },
    mediaCard(entry) { const card=new Node('button'); card.tagName='button'; card.entry=entry; card.setAttribute('data-nav',''); card.textContent=entry.title; card.focus=()=>{env.document.activeElement=card;}; return card; },
    button(label) { const button=new Node('button'); button.tagName='button'; button.textContent=label; button.focus=()=>{env.document.activeElement=button;}; return button; },
    focus(node) { if (node) env.document.activeElement=node; },
    document:{activeElement:null}};
  for (const id of ['home-history-list','home-history-controls','home-history-page','home-history-previous','home-history-next']) new Node(id);
  vm.createContext(env); vm.runInContext(handlers,env);
  return {env,nodes};
}

test('home history pages through all returned entries and preserves D-pad focus',()=>{
  const entries=Array.from({length:25},(_,index)=>({id:'history-'+index,title:'History '+index}));
  const kit=harness(entries),list=kit.nodes.get('home-history-list');
  kit.env.renderHistory(list,entries);
  assert.equal(list.children.length,12);
  assert.equal(kit.nodes.get('home-history-page').textContent,'1 / 3');
  assert.equal(kit.nodes.get('home-history-next').hidden,false);
  kit.env.pageHistory(1);
  assert.equal(list.children.length,12);
  assert.equal(list.children[0].getAttribute('data-history-index'),'12');
  assert.equal(kit.nodes.get('home-history-page').textContent,'2 / 3');
  assert.equal(kit.env.document.activeElement.getAttribute('data-history-index'),'12');
  const last=list.children[11];
  assert.equal(kit.env.moveHomeHistory(39,last),true);
  assert.equal(kit.nodes.get('home-history-page').textContent,'3 / 3');
  assert.equal(kit.env.document.activeElement.getAttribute('data-history-index'),'24');
});
