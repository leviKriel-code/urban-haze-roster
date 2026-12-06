/* roster drafter: simulated annealing over shift slots. Pure function, no DOM. */
function solveRoster(I){
 // I: {dates:[iso], wd:[0-6], needU:[n], needC:[n], people:[{id,shops:{u,c},days:[bool x7],always:[bool x7],target:null|n}],
 //     prev:{id:{run:int(days in a row worked up to the day before start), lastC:bool, lastOff:bool}}, rules:{maxRun,minRun,noDoubleOff,noSingleCZ}, iters, restarts, seed}
 const D=I.dates.length,PP=I.people,NP=PP.length,R=I.rules;let seed=I.seed||12345;
 const rnd=()=>{seed=(seed*1664525+1013904223)>>>0;return seed/4294967296},ri=n=>Math.floor(rnd()*n);
 const el=(p,d,s)=>PP[p].shops[s]&&PP[p].days[I.wd[d]];
 const auto=PP.map(p=>p.target==null);const fixedSum=PP.reduce((a,p)=>a+(p.target==null?0:p.target),0);
 const total=I.needU.reduce((a,b)=>a+b,0)+I.needC.reduce((a,b)=>a+b,0);const nAuto=auto.filter(x=>x).length;
 const share=nAuto?(total-fixedSum)/nAuto:0,lo=PP.map(p=>p.target==null?Math.floor(share):p.target),hi=PP.map(p=>p.target==null?Math.ceil(share):p.target);
 const czElig=PP.map((p,i)=>auto[i]&&p.shops.c);const nCz=czElig.filter(x=>x).length;const czTotal=I.needC.reduce((a,b)=>a+b,0);
 const czShare=nCz?czTotal/nCz:0;const weDays=I.wd.map(w=>w===0||w===6);
 const prev=PP.map(p=>I.prev[p.id]||{run:0,lastC:false,lastOff:true});
 function cost(U,C,detail){let c=0;const out=detail?[]:null;const W=[];for(let p=0;p<NP;p++)W.push(new Array(D).fill(0));const Z=[];for(let p=0;p<NP;p++)Z.push(new Array(D).fill(0));
  for(let d=0;d<D;d++){for(const p of U[d]){W[p][d]++}for(const p of C[d]){W[p][d]++;Z[p][d]=1}}
  for(let p=0;p<NP;p++){const P_=PP[p];let n=0,cz=0,we=0;
   for(let d=0;d<D;d++){const w=W[p][d];if(w>1){c+=1000;out&&out.push(`${P_.id} twice on ${I.dates[d]}`)}if(w){n++;if(Z[p][d])cz++;if(weDays[d])we++}
    if(P_.always[I.wd[d]]&&P_.days[I.wd[d]]&&!w){c+=500;out&&out.push(`${P_.id} should always work ${I.dates[d]}`)}}
   if(n<lo[p]){c+=300*(lo[p]-n);out&&out.push(`${P_.id} has ${n} shifts (wanted ${lo[p]})`)}if(n>hi[p]){c+=300*(n-hi[p]);out&&out.push(`${P_.id} has ${n} shifts (wanted ${hi[p]})`)}
   // runs
   let run=prev[p].run;for(let d=0;d<D;d++){if(W[p][d]){run++;if(run>R.maxRun){c+=400;out&&out.push(`${P_.id} works more than ${R.maxRun} days in a row around ${I.dates[d]}`)}}else run=0}
   if(auto[p]){
    if(R.noDoubleOff){let lastOff=prev[p].lastOff&&false;for(let d=0;d<D;d++){const off=!W[p][d];if(off&&lastOff){c+=200;out&&out.push(`${P_.id} has 2 days off in a row (${I.dates[d]})`)}lastOff=off}}
    if(R.minRun){let s=-1;for(let d=0;d<=D;d++){const off=d===D||!W[p][d];if(off){if(s>=0){const len=d-s;const atEdge=s===0||d===D;if(!atEdge&&len<R.minRun){c+=60*(R.minRun-len)}}s=-1}else if(s<0)s=d}}
    if(czElig[p]){c+=40*Math.max(0,Math.abs(cz-czShare)-0.5)}
   }
   if(R.noSingleCZ&&P_.shops.c){for(let d=0;d<D;d++){if(!Z[p][d])continue;const L=d>0?Z[p][d-1]:(prev[p].lastC?1:0),Rr=d<D-1?Z[p][d+1]:1;if(!L&&!Rr){c+=200;out&&out.push(`${P_.id} has a single Cannabi.ZA shift on ${I.dates[d]}`)}}}
   // continuity bonus
   for(let d=1;d<D;d++){if(Z[p][d]&&Z[p][d-1])c-=5;else if(W[p][d]&&W[p][d-1]&&!Z[p][d]&&!Z[p][d-1])c-=3}
   if(prev[p].lastC&&Z[p][0])c-=5;
   PP[p]._we=we;
  }
  // weekend fairness among auto people
  const wes=PP.map((p,i)=>auto[i]?p._we:null).filter(x=>x!=null);if(wes.length){const m=wes.reduce((a,b)=>a+b,0)/wes.length;wes.forEach(x=>c+=30*Math.max(0,Math.abs(x-m)-1))}
  return detail?{cost:c,issues:out}:c}
 function init(){const U=[],C=[],cnt=new Array(NP).fill(0);
  for(let d=0;d<D;d++){const used=new Set(),pick=(s)=>{let best=-1,bs=1e9;for(let p=0;p<NP;p++){if(used.has(p)||!el(p,d,s))continue;let sc=cnt[p]/Math.max(1,hi[p])+rnd()*0.3;if(PP[p].always[I.wd[d]])sc-=5;if(sc<bs){bs=sc;best=p}}
    if(best<0){for(let p=0;p<NP;p++)if(!used.has(p)&&PP[p].shops[s]){best=p;break}}if(best<0)best=ri(NP);used.add(best);cnt[best]++;return best};
   const c=[];for(let k=0;k<I.needC[d];k++)c.push(pick("c"));const u=[];for(let k=0;k<I.needU[d];k++)u.push(pick("u"));U.push(u);C.push(c)}return[U,C]}
 if(I.evalRows){const ix={};PP.forEach((p,i)=>ix[p.id]=i);const U=I.evalRows.map(r=>r.u.map(x=>ix[x])),C=I.evalRows.map(r=>r.c.map(x=>ix[x]));return cost(U,C,true)}
 let best=null,bestC=1e18;const iters=I.iters||60000,restarts=I.restarts||6;
 for(let r=0;r<restarts;r++){let [U,C]=init();let cur=cost(U,C),T0=80,T1=0.3;let lb=cur,lU=U.map(a=>a.slice()),lC=C.map(a=>a.slice());
  for(let it=0;it<iters;it++){const T=T0*Math.pow(T1/T0,it/iters);const mv=rnd();let undo=null;
   if(mv<0.45){const d=ri(D),isC=rnd()<0.5&&C[d].length,arr=isC?C[d]:U[d];if(!arr.length)continue;const k=ri(arr.length),p=ri(NP);if(!el(p,d,isC?"c":"u"))continue;const old=arr[k];arr[k]=p;undo=()=>{arr[k]=old}}
   else if(mv<0.85){const s=rnd()<0.5?"c":"u",A=s==="c"?C:U,d1=ri(D),d2=ri(D);if(!A[d1].length||!A[d2].length||d1===d2)continue;const k1=ri(A[d1].length),k2=ri(A[d2].length),p=A[d1][k1],q=A[d2][k2];if(!el(q,d1,s)||!el(p,d2,s))continue;A[d1][k1]=q;A[d2][k2]=p;undo=()=>{A[d1][k1]=p;A[d2][k2]=q}}
   else{const d=ri(D);if(!U[d].length||!C[d].length)continue;const a=ri(U[d].length),b=ri(C[d].length),p=U[d][a],q=C[d][b];if(!el(q,d,"u")||!el(p,d,"c"))continue;U[d][a]=q;C[d][b]=p;undo=()=>{U[d][a]=p;C[d][b]=q}}
   const nc=cost(U,C);if(nc<=cur||rnd()<Math.exp((cur-nc)/T)){cur=nc;if(cur<lb){lb=cur;lU=U.map(a=>a.slice());lC=C.map(a=>a.slice())}}else undo()}
  if(lb<bestC){bestC=lb;best=[lU,lC]}}
 const det=cost(best[0],best[1],true);const issues=[...new Set(det.issues)];
 return{rows:I.dates.map((ds,d)=>({ds,u:best[0][d].map(p=>PP[p].id),c:best[1][d].map(p=>PP[p].id)})),cost:det.cost,issues,share:{lo,hi}}}
if(typeof module!=="undefined")module.exports={solveRoster};
