'use strict';

const assert = require('node:assert/strict');
const test = require('node:test');
const {create} = require('../platform/dvr_files.js');

function nativeStorage() {
  const files=new Map(), chunks=[];
  let directory=null, throwOnClose=false, throwOnResolve=false;
  const missing=()=>Object.assign(Error('missing'),{name:'NotFoundError'});
  const url='file:///opt/usr/home/owner/apps_rw/TVBroWebTV/data/tvbro_dvr_v1/';
  function makeFile(name) {
    let bytes=0;
    return {name,isDirectory:false,get fileSize(){return bytes;},toURI:()=>url+name,
      openStream(mode,ready){
        assert.equal(mode,'a');
        ready({writeBytes(chunk){assert.equal(chunk.length%188,0);chunks.push(chunk.length);bytes+=chunk.length;},
          close(){if(throwOnClose)throw Error('close failed');}});
      }
    };
  }
  const fs={resolve(dir,ready){
    assert.equal(dir,'wgt-private');
    ready({resolve(){if(!directory)throw missing();return directory;},createDirectory(name){
      assert.equal(name,'tvbro_dvr_v1');
      return(directory={isDirectory:true,toURI:()=>url,resolve(target){
        if(throwOnResolve)throw Error('I/O failed');
        if(!files.has(target))throw missing();return files.get(target);
      },createFile(target){
        const file=makeFile(target);files.set(target,file);return file;
      },deleteFile(path,done){
        assert.match(path,/^wgt-private\/tvbro_dvr_v1\//);
        files.delete(path.split('/').pop());done();
      }});
    }});
  }};
  const environment={tizen:{filesystem:fs,systeminfo:{getPropertyValue(property,callback){
    assert.equal(property,'STORAGE');callback({units:[{type:'INTERNAL',availableCapacity:280000000}]});
  }}}};
  return {store:create(environment),chunks,files,url,failClose(){throwOnClose=true;},failResolve(){throwOnResolve=true;}};
}

test('writes bounded packet-aligned native blocks and resolves only an owned recording',async()=>{
  const fixture=nativeStorage(),{store}=fixture;
  assert.equal(await store.free(),280000000);
  const bytes=new ArrayBuffer(188*300);
  await store.append('rec-1000-1',bytes);
  assert.equal(await store.size('rec-1000-1'),bytes.byteLength);
  assert.deepEqual(fixture.chunks,[188*128,188*128,188*44]);
  assert.equal(await store.directoryUrl(),fixture.url);
  assert.equal(await store.url('rec-1000-1'),fixture.url+'rec-1000-1.ts');
  await assert.rejects(store.url('../rec-1000-1'));
  await store.remove('rec-1000-1');
  assert.equal(fixture.files.size,0);
});

test('rejects native write completion errors',async()=>{
  const fixture=nativeStorage();
  fixture.failClose();
  await assert.rejects(fixture.store.append('rec-1000-1',new ArrayBuffer(188)),/storage/);
});

test('only an absent recording can be removed without deleting its file',async()=>{
  const {store,files,failResolve}=nativeStorage();
  await store.remove('rec-1000-1');
  await store.append('rec-1000-1',new ArrayBuffer(188));
  failResolve();
  await assert.rejects(store.remove('rec-1000-1'),/storage/);
  assert.equal(files.size,1);
});
