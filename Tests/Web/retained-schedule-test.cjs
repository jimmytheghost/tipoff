const fs = require('node:fs');
const vm = require('node:vm');
const assert = require('node:assert/strict');
const source = fs.readFileSync('web/guide.js','utf8');
function node() {
  return {textContent:'',children:[],hidden:false,
    append(...items){this.children.push(...items);},
    replaceChildren(...items){this.children=items;},
    querySelectorAll(){return [];},
    querySelector(){return null;},
    get childElementCount(){return this.children.length;}
  };
}
const national={group:node(),title:node(),games:node(),gameCount:node()};
const section={section:node(),title:node(),gameCount:node(),status:node(),results:node(),national};
const ctx=vm.createContext({
  sections:new Map([['nba',section]]),followedTeams:new Map(),zone:'America/Denver',
  stampFormat:{format:date=>date.toISOString()},matchupSizes:{unobserve(){}},
  element:()=>node(),gameRow:()=>node(),isNationalBroadcast:()=>false,
  updateHighlightHeadings(){},resetSummary(value){value.group.hidden=true;value.games.replaceChildren();},
  updateSourceStatus(id,node,state,text){node.textContent=text;node.state=state;},
  URLSearchParams,fetchSchedule:undefined
});
vm.runInContext(source.slice(source.indexOf('function scheduleRenderSignature'),source.indexOf('async function loadDay')),ctx);
const snapshot={day:'2026-11-10',timeZone:'America/Denver',source:'Fixture',fetchedAt:'2026-11-10T10:00:00Z',
 games:[{broadcasts:[{name:'ESPN',category:'National'}],awayCode:'BOS',homeCode:'PHI'}]};
// Simulate the encoder returning a different object-key order at every depth.
function reordered(value) {
 if (Array.isArray(value)) return value.map(reordered);
 if (value && typeof value === 'object') return Object.fromEntries(Object.entries(value).reverse().map(([key,item])=>[key,reordered(item)]));
 return value;
}
(async()=>{
 const signal=new AbortController().signal;
 ctx.fetchSchedule=async(p,s,show)=>{
  const value={snapshot,saved:false};show(value);
  const list=section.results.children[0];
  const row=list.children[0];row.open=true;
  for(let poll=0;poll<5;poll++) show(poll%2 ? value : reordered(value));
  assert.equal(section.results.children[0],list);
  assert.equal(list.children[0],row);
  assert.equal(row.open,true);
  return value;
 };
 await ctx.loadLeague('nba',snapshot.day,signal);
 assert.equal(section.gameCount.textContent,'1 game');
 ctx.fetchSchedule=async()=>{throw new Error('offline');};
 await ctx.loadLeague('nba',snapshot.day,signal);
 assert.equal(section.gameCount.textContent,'1 game');
 assert.match(section.status.textContent,/Saved listings 2026-11-10T10:00:00.000Z/);
 assert.match(section.status.textContent,/Refresh failed/);
 assert.doesNotMatch(section.status.textContent,/Refreshing/);
 await ctx.loadLeague('nba','2026-11-11',signal);
 assert.equal(section.status.state,'unavailable');
 assert.equal(section.gameCount.textContent,'');
 ctx.fetchSchedule=async(p,s,show)=>{show({snapshot:{...snapshot,games:null},saved:false});};
 await ctx.loadLeague('nba',snapshot.day,signal);
 assert.equal(section.gameCount.textContent,'1 game');
 ctx.fetchSchedule=async(p,s,show)=>{show({snapshot:{...snapshot,fetchedAt:'2026-11-10T11:00:00Z',games:[]},saved:false});return {snapshot};};
 await ctx.loadLeague('nba',snapshot.day,signal);
 assert.equal(section.gameCount.textContent,'0 games');
 assert.match(section.status.textContent,/11:00:00/);
 // Canonical comparison must still detect real content, freshness, and state changes.
 const signature=ctx.scheduleRenderSignature({snapshot,saved:false});
 assert.equal(signature,ctx.scheduleRenderSignature(reordered({snapshot,saved:false})));
 for (const value of [
  {snapshot:{...snapshot,fetchedAt:'2026-11-10T12:00:00Z'},saved:false},
  {snapshot,saved:true},
  {snapshot:{...snapshot,source:'ESPN fallback'},saved:false},
  {snapshot:{...snapshot,games:[{...snapshot.games[0],homeCode:'DEN'}]},saved:false},
  {snapshot:{...snapshot,games:[{...snapshot.games[0],broadcasts:[{name:'ABC',category:'National'}]}]},saved:false},
 ]) assert.notEqual(signature,ctx.scheduleRenderSignature(value));
 assert.notEqual(ctx.scheduleRenderSignature({games:['first','second']}),ctx.scheduleRenderSignature({games:['second','first']}));
 console.log('7 retained-schedule scenarios passed: initial, reordered polling retains rows, offline, isolated date, malformed, fresh replacement, meaningful signature changes');
})().catch(error=>{console.error(error);process.exitCode=1;});
