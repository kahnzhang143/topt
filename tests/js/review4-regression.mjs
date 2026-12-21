import fs from "fs";
const appUrl = new URL("../../src/Web/app.js", import.meta.url);

function refreshHarness(source) {
  const start = source.indexOf("async function refreshState() {");
  const end = source.indexOf("/* ---------------- actions", start);
  if (start < 0 || end < start) { throw new Error("refresh functions not found"); }
  const body = source.slice(start, end);
  const state = {busy:false, connected:false, snapshot:null, lastUsage:null, sessionIdentity:"/p|start", turnId:"", buffered:[]};
  const requests=[],versions=[],renders=[];
  let errors=0;
  const getJson=function(url){return new Promise(function(resolve,reject){requests.push({url:url,resolve:resolve,reject:reject,identity:state.sessionIdentity});});};
  const els={};["modelName","agentName","projectName","version","sessionTitle"].forEach(function(key){els[key]={textContent:"",title:""};});
  els.sessionList={querySelector:function(){return {skeleton:true};}};
  const noop=function(){};
  const transcript={setExpandDetails:noop,renderTurns:function(turns){renders.push(turns);},addQuestion:noop,addPermission:noop,hasQuestion:function(){return false;},hasPermission:function(){return false;}};
  const names=["state","getJson","setSessionVersion","filesHidden","filesPanel","els","t","transcript","sidebar","setLang","getLang","applyI18n","document","setConnected","applyServerTheme","setBusy","replayEvents","adoptTurn","renderUsageChip","settings","showSessionListError"];
  const values=[state,getJson,function(v){versions.push(v);},function(){return true;},{load:noop},els,function(v){return v;},transcript,{setData:noop},noop,function(){return "en";},noop,{},noop,noop,function(v){state.busy=v;},noop,function(gate,id){gate.turnId=id;return [];},noop,{refreshAbout:noop},function(){errors++;}];
  const factory=new Function(...names,"let stateRefreshSequence=0;\n"+body+"\nreturn {refreshState,loadCurrentSession};");
  const api=factory(...values);
  return {api:api,state:state,requests:requests,versions:versions,renders:renders,errors:function(){return errors;},states:function(){return requests.filter(function(r){return r.url==="/api/state";});},histories:function(){return requests.filter(function(r){return r.url==="/api/session/current";});}};
}
function snapshot(id,version,busy){return {project:"/p",session:{id:id,title:id},model:"m",agent:"build",version:"test",sessionVersion:version,busy:Boolean(busy),turnId:id+"-turn",expandDetails:false,hasLanguage:false};}
async function flush(){for(let n=0;n<12;n++){await Promise.resolve();}}

export async function runReview4Tests(sourceOverride) {
  const source = sourceOverride === undefined ? fs.readFileSync(appUrl,"utf8") : sourceOverride;
  const rows=[];
  function assert(ok,text){if(!ok){throw new Error(text);}}
  async function test(name,body){try{await body();rows.push({name:name,ok:true});}catch(err){rows.push({name:name,ok:false,error:String(err.message||err)});}}
  await test("refresh: publish new identity before starting its history load",async function(){
    const h=refreshHarness(source);const job=h.api.refreshState();h.states()[0].resolve(snapshot("B",2,false));await flush();
    assert(h.histories().length===1,"one history load");
    assert(h.histories()[0].identity==="/p|B","history captured the new identity, not the previous one");
    h.histories()[0].resolve({turns:[{id:"B"}],usage:{},model:"m",contextLimit:100});await flush();await job;
    assert(h.renders.length===1&&h.renders[0][0].id==="B","new history must render");
  });
  await test("refresh: an old response cannot replace newer snapshot/version/busy/turn",async function(){
    const h=refreshHarness(source);const first=h.api.refreshState(),second=h.api.refreshState();
    h.states()[1].resolve(snapshot("B",22,true));await flush();h.states()[0].resolve(snapshot("A",11,false));await flush();await Promise.all([first,second]);
    assert(h.state.snapshot.session.id==="B","new snapshot stays authoritative");
    assert(h.versions.length===1&&h.versions[0]===22,"old version cannot be adopted");
    assert(h.state.busy&&h.state.turnId==="B-turn","running new turn cannot be ended or rebound by old state");
  });
  await test("refresh: obsolete failure does not replace newer loading with an error",async function(){
    const h=refreshHarness(source);const first=h.api.refreshState(),second=h.api.refreshState();
    h.states()[0].reject(new Error("old request failed"));await flush();assert(h.errors()===0,"ignore an obsolete error while the newer request is pending");
    h.states()[1].resolve(snapshot("start",2,false));await flush();await Promise.all([first,second]);
  });
  await test("refresh: the latest failure is still visible and preserves prior state",async function(){
    const h=refreshHarness(source);const saved=snapshot("saved",5,false);h.state.snapshot=saved;
    const job=h.api.refreshState();h.states()[0].reject(new Error("latest request failed"));await job;
    assert(h.errors()===1,"latest error must be shown");assert(h.state.snapshot===saved,"failure does not wipe previous state");
  });
  await test("refresh: unchanged identity does not needlessly replace history",async function(){
    const h=refreshHarness(source);const job=h.api.refreshState();h.states()[0].resolve(snapshot("start",3,false));await job;
    assert(h.histories().length===0,"same identity keeps its history");assert(h.versions[0]===3,"version still refreshes");
  });
  return rows;
}
