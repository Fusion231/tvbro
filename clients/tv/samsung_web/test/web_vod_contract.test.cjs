'use strict';
const assert = require('node:assert/strict');
const test = require('node:test');
const {create} = require('../platform/web_vod.js');

function harness(tracks=[], admit) {
  const nativeNode={hidden:false}, calls=[], listeners=new Map();
  const video={currentTime:0,duration:600,readyState:0,paused:true,ended:false,
    style:{},hidden:true,
    set src(value){this._src=value;},get src(){return this._src;},
    canPlayType:()=> 'probably',setAttribute(){},removeAttribute(){this._src='';},
    addEventListener(name,fn){if(!listeners.has(name))listeners.set(name,new Set());listeners.get(name).add(fn);},
    removeEventListener(name,fn){listeners.get(name)?.delete(fn);},
    trigger(name){for(const callback of [...(listeners.get(name)||[])])callback();},
    load(){if(this.src){this.readyState=4;queueMicrotask(()=>this.trigger('loadedmetadata'));}},
    play(){this.paused=false;this.trigger('playing');return Promise.resolve();},
    pause(){this.paused=true;this.trigger('pause');}
  };
  const native={
    open:(url,opts)=>{calls.push(['open',url,opts]);return Promise.resolve({});},
    stop:()=>{calls.push(['stop']);return Promise.resolve();},
    setSpeed:rate=>{calls.push(['rate',rate]);return Promise.resolve({});},
    getState:()=>({playing:true,position:23,duration:600}),
    getTracks:()=>tracks,getCapabilities:()=>({playbackSpeeds:[1,2,4,8]}),
    onState(){},setRect(){},setDisplayMode(){},openRecording:()=>Promise.resolve()
  };
  const env={document:{body:{insertBefore(){}},getElementById:()=>nativeNode,createElement:()=>video}};
  return {player:create(env,native,admit),calls,video,nativeNode};
}

test('offers and applies actual browser fractional playback only for an ordinary MP4 without additional tracks or headers',async()=>{
  const {player,calls,video,nativeNode}=harness();
  await player.open('https://fixture.invalid/sample.mp4',{isLive:false,headers:{}});
  assert.deepEqual(player.getSpeedOptions(),[.5,.75,1,1.25,1.5,2,4,8]);
  await player.setSpeed(.75);
  assert.deepEqual(calls.map(row=>row[0]),['open','stop']);
  assert.equal(video.playbackRate,.75);
  assert.equal(video.currentTime,23);
  assert.equal(video.hidden,false);
  assert.equal(nativeNode.hidden,true);
  assert.equal(player.getState().speed,.75);
  await player.stop();
  assert.equal(nativeNode.hidden,false);
  assert.equal(video.hidden,true);
});

test('keeps native playback for live, protected and multiple-track streams',async()=>{
  for(const [url,opts,tracks] of [
    ['https://fixture.invalid/a.m3u8',{isLive:true},[]],
    ['https://fixture.invalid/a.mp4',{isLive:false,headers:{Cookie:'secret'}},[]],
    ['https://fixture.invalid/a.mp4',{isLive:false},[{type:'AUDIO'},{type:'AUDIO'}]]
  ]){
    const {player,calls}=harness(tracks);
    await player.open(url,opts);
    assert.deepEqual(player.getSpeedOptions(),[1,2,4,8]);
    await player.setSpeed(2);
    assert.deepEqual(calls.map(row=>row[0]),['open','rate']);
  }
});

test('a provider cooldown leaves the native VOD session active before any browser request',async()=>{
  const {player,calls,video}=harness([],async()=>{throw new Error('HTTP 429');});
  await player.open('https://fixture.invalid/sample.mp4',{isLive:false});
  await assert.rejects(player.setSpeed(.75),/429/);
  assert.deepEqual(calls.map(row=>row[0]),['open']);
  assert.equal(video.src,undefined);
  assert.equal(player.getState().playing,true);
});
