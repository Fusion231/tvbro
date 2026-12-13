'use strict';

const assert = require('node:assert/strict');
const test = require('node:test');
const {create, parsePlaylist} = require('../platform/dvr.js');

const origin = 'http://fixture.invalid/live/';
const owner = {id:'local:one'};
const channel = {sourceId:'first',channelId:'ch1',title:'Channel 1'};
const packet = size => {
  const result = new Uint8Array(188 * size);
  for (let offset=0;offset<result.length;offset+=188) result[offset]=0x47;
  return result.buffer;
};

function harness(start=1000) {
  let time=start, free=512*1024*1024;
  const requests=[], activities=[], files=new Map(), timers=new Map();
  let nextTimer=0, models={}, responses={}, resolvedUrl=origin+'playlist.m3u8', failedStatus=null;
  const dvr=create({
    now:()=>time,
    setTimeout(work,delay){const id=++nextTimer;timers.set(id,{work,at:time+delay});return id;},
    clearTimeout(id){timers.delete(id);},
    getState:()=>structuredClone(models),
    onCapture:active=>activities.push(active),
    saveState:async next=>{
      if(failedStatus&&next.recordings.some(row=>row.status===failedStatus)){
        failedStatus=null;throw new Error('Temporary recording metadata failure');
      }
      models=structuredClone(next);
    },
    context:()=>owner,
    canRepeat:()=>Promise.resolve(true),
    resolve:async()=>({url:resolvedUrl}),
    request:async (url,options)=>{
      requests.push({url,...options});
      return responses[url];
    },
    storage:{
      available:()=>true,
      free:async()=>free,
      append:async(id,bytes)=>files.set(id,(files.get(id)||0)+bytes.byteLength),
      size:async id=>files.get(id)||0,
      url:async id=>'file:///private/tvbro_dvr_v1/'+id+'.ts',
      remove:async id=>files.delete(id)
    }
  });
  return {dvr,files,requests,activities,timers,reply:(name,value)=>{responses[origin+name]=value;},setTime:value=>{time=value;},
    resolveTo:name=>{resolvedUrl=origin+name;},failSaveOnce:status=>{failedStatus=status;},
    setFree:bytes=>{free=bytes;},
    snapshot:()=>structuredClone(models)};
}

test('bounded HLS parser handles sequence, URLs, master selection and unsupported formats',()=>{
  assert.deepEqual(parsePlaylist('#EXTM3U\n#EXT-X-MEDIA-SEQUENCE:100\n#EXT-X-TARGETDURATION:4\n#EXTINF:4,\na.ts\n#EXT-X-ENDLIST',origin+'live.m3u8'),{
    segments:[{id:100,duration:4,url:origin+'a.ts'}],target:4,complete:true
  });
  assert.deepEqual(parsePlaylist('#EXTM3U\n#EXT-X-STREAM-INF:BANDWIDTH=4000000\na.m3u8\n#EXT-X-STREAM-INF:BANDWIDTH=1000000\nb.m3u8',origin+'master.m3u8'),{variant:origin+'b.m3u8'});
  assert.throws(()=>parsePlaylist('#EXTM3U\n#EXT-X-KEY:METHOD=AES-128,URI="secret"\n#EXTINF:4,\na.ts',origin),/encrypted/i);
  assert.throws(()=>parsePlaylist('#EXTM3U\n#EXT-X-MAP:URI="init.mp4"\n#EXTINF:4,\na.m4s',origin),/format/i);
});

test('live HLS reuses its resolved URI, never re-fetches completed segments, and retains playable media',async()=>{
  const t=harness();
  t.reply('playlist.m3u8',{body:'#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXT-X-MEDIA-SEQUENCE:42\n#EXTINF:4,\na.ts',url:origin+'playlist.m3u8'});
  t.reply('a.ts',{bodyBuffer:packet(2)});
  t.reply('b.ts',{bodyBuffer:packet(1)});
  await t.dvr.start(channel);
  t.reply('playlist.m3u8',{body:'#EXTM3U\n#EXT-X-TARGETDURATION:4\n#EXT-X-MEDIA-SEQUENCE:42\n#EXTINF:4,\na.ts\n#EXTINF:4,\nb.ts\n#EXT-X-ENDLIST',url:origin+'playlist.m3u8'});
  t.setTime(5100);
  await t.dvr.tick();
  const state=await t.dvr.list();
  assert.equal(state.recordings[0].status,'complete');
  assert.equal(state.recordings[0].bytes,564);
  assert.equal(state.recordings[0].duration,8);
  assert.deepEqual(t.activities,[true,false]);
  assert.deepEqual(t.requests.map(r=>r.url),[origin+'playlist.m3u8',origin+'a.ts',origin+'playlist.m3u8',origin+'b.ts']);
  assert.match(await t.dvr.playbackUrl(state.recordings[0].id),/^file:/);
  assert.ok(!JSON.stringify(t.snapshot()).includes('fixture.invalid'));
});

test('rejects overlapping schedules and never starts a missed occurrence',async()=>{
  const t=harness();
  await t.dvr.schedule({...channel,startAt:2000,endAt:3000});
  await assert.rejects(t.dvr.schedule({...channel,startAt:2999,endAt:4000}),/overlap/i);
  t.setTime(3001);
  await t.dvr.tick();
  assert.equal((await t.dvr.list()).schedules[0].status,'missed');
  assert.equal(t.requests.length,0);
});

test('retries a terminal write without repeating an occurrence or mutating its completed state',async()=>{
  const t=harness();
  t.reply('playlist.m3u8',{body:'#EXTM3U\n#EXTINF:4,\na.ts\n#EXT-X-ENDLIST',url:origin+'playlist.m3u8'});
  t.reply('a.ts',{bodyBuffer:packet(2)});
  await t.dvr.schedule({...channel,startAt:2000,endAt:3000,repeat:[0,1,2,3,4,5,6]});
  t.failSaveOnce('complete');
  t.setTime(2000);
  await t.dvr.tick();
  const saved=t.snapshot();
  assert.equal(saved.recordings[0].status,'complete');
  assert.equal(saved.schedules.filter(row=>row.status==='scheduled').length,1);
});

test('a provider refusal ends capture and never retries the stream automatically',async()=>{
  const t=harness();
  t.reply('playlist.m3u8',{status:429});
  await assert.rejects(t.dvr.start(channel),/429/);
  await t.dvr.tick();
  assert.equal(t.requests.length,1);
  assert.equal((await t.dvr.list()).recordings[0].status,'failed');
});

test('low disk space prevents a recording before any request and reports usable capacity',async()=>{
  const t=harness();
  t.setFree(8*1024*1024);
  await assert.rejects(t.dvr.start(channel),{code:'dvr_space'});
  assert.equal(t.requests.length,0);
  assert.deepEqual((await t.dvr.list()).quota,{usedBytes:0,limitBytes:0});
});

test('records MPEG-TS over one streamed request and closes it on stop',async()=>{
  const t=harness(), bytes=new Uint8Array(packet(3));
  const parts=[bytes.subarray(0,250),bytes.subarray(250)];
  let closed=0;
  t.resolveTo('direct.ts');
  t.reply('direct.ts',{bodyStream:{next:async()=>parts.shift()||null,close(){closed++;}}});
  await t.dvr.start(channel);
  t.setTime(2000);await t.dvr.tick();
  await t.dvr.stop();
  assert.equal(closed,1);
  assert.equal(t.requests.length,1);
  assert.equal(t.requests[0].stream,true);
  const row=(await t.dvr.list()).recordings[0];
  assert.equal(row.status,'complete');
  assert.equal(row.bytes,bytes.length);
});
