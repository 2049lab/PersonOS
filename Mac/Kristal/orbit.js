'use strict';

// The projected scene uses screen coordinates: +x right, +y down, +z toward the eye.
// Rotations from input act in screen space. Auto-rotation acts around the disk's own axis.
function galaxyOrbit() {
  function turn(x,y,z) {
    const angle=Math.hypot(x,y,z);
    const k=angle ? Math.sin(angle/2)/angle : .5;
    return [x*k,y*k,z*k,Math.cos(angle/2)];
  }
  function multiply([x,y,z,w],[a,b,c,d]) {
    const q=[w*a+x*d+y*c-z*b,w*b-x*c+y*d+z*a,w*c+x*b-y*a+z*d,w*d-x*a-y*b-z*c];
    const n=Math.hypot(...q);
    return q.map(v=>v/n);
  }
  // Column-major, also passed directly to the particle shader.
  function matrix([x,y,z,w]) {
    return [
      1-2*(y*y+z*z),2*(x*y+z*w),2*(x*z-y*w),
      2*(x*y-z*w),1-2*(x*x+z*z),2*(y*z+x*w),
      2*(x*z+y*w),2*(y*z-x*w),1-2*(x*x+y*y)
    ];
  }
  function blend(a,b,t) {
    const direction=a.reduce((sum,v,i)=>sum+v*b[i],0)<0?-1:1;
    const q=a.map((v,i)=>v*(1-t)+b[i]*t*direction);
    const n=Math.hypot(...q);
    return q.map(v=>v/n);
  }
  const home=multiply(turn(0,0,-.236),turn(1.085,0,0));
  // Lens offsets keep cursor zoom anchored. Camera travel is projected at each star’s depth.
  const initial={q:home,far:home,dx:0,dy:0,tx:0,ty:0,zoom:1};
  let state={...initial}, goal=null, pivot=null;
  let width=0,height=0,scale=1;
  const distance=2.65;
  function resize(w,h) {
    const size=Math.min(w*.414,h*.714);
    for(const s of [state,goal?.to,goal?.from]) if(s) {
      s.dx*=size/scale;
      s.dy*=size/scale;
      s.tx*=size/scale;
      s.ty*=size/scale;
    }
    width=w;
    height=h;
    scale=size;
  }
  function view(time) {
    return {width,height,time,scale,distance,zoom:state.zoom,size:scale*state.zoom,
      x:width/2+state.dx,y:height*.51+state.dy,tx:state.tx,ty:state.ty,
      rotation:matrix(state.q),background:matrix(state.far)};
  }
  function project(p,v) {
    const m=v.rotation;
    const x=p.x*m[0]+p.y*m[3]+p.z*m[6];
    const y=p.x*m[1]+p.y*m[4]+p.z*m[7];
    p.depth=p.x*m[2]+p.y*m[5]+p.z*m[8];
    p.factor=v.distance/(v.distance-p.depth);
    p.u=v.x+(x*v.size+v.tx)*p.factor;
    p.v=v.y+(y*v.size+v.ty)*p.factor;
    p.visible=p.u>=-12 && p.u<width+12 && p.v>=-12 && p.v<height+12;
  }
  function begin(depth=0) {
    goal=null;
    // Rotate around the point under the viewport centre, even after a cursor-centred zoom.
    const m=matrix(state.q),k=(distance-depth)/distance,size=scale*state.zoom;
    const x=(-state.dx*k-state.tx)/size,y=(-state.dy*k-state.ty)/size;
    pivot={x:m[0]*x+m[1]*y+m[2]*depth,
           y:m[3]*x+m[4]*y+m[5]*depth,
           z:m[6]*x+m[7]*y+m[8]*depth};
  }
  function rotate(dx,dy) {
    const speed=1.26/(scale*Math.sqrt(state.zoom));
    state.q=multiply(turn(-dy*speed,dx*speed,0),state.q);
    state.far=multiply(turn(-dy*speed*.24,dx*speed*.24,0),state.far);
    if(pivot) {
      const v=view(0);
      project(pivot,v);
      state.dx=v.x-pivot.u;
      state.dy=v.y-pivot.v;
    }
  }
  function pan(dx,dy,plane=1) {
    state.tx+=dx/plane;
    state.ty+=dy/plane;
  }
  function reframe(dx,dy) {
    state.dx+=dx;
    state.dy+=dy;
  }
  function spin(dt) {
    state.q=multiply(state.q,turn(0,0,dt*.000044));
    state.far=multiply(state.far,turn(0,0,dt*.000004));
  }
  function tween(to,ms) {
    if(ms) goal={from:{...state},to,start:performance.now(),ms};
    else {state=to;goal=null}
  }
  function advance(now) {
    if(!goal) return;
    const {from,to,start,ms}=goal;
    const u=Math.min(1,Math.max(0,(now-start)/ms));
    if(u===1){state=to;goal=null;return}
    const t=u*u*(3-2*u);
    // Interpolate magnification proportionally, with offsets travelling on the same path.
    state.zoom=from.zoom*Math.pow(to.zoom/from.zoom,t);
    const span=to.zoom-from.zoom;
    const ratio=Math.abs(span)<1e-7?t:(state.zoom-from.zoom)/span;
    for(const key of ['dx','dy','tx','ty'])state[key]=from[key]+(to[key]-from[key])*ratio;
    state.q=blend(from.q,to.q,t);
    state.far=blend(from.far,to.far,t);
  }
  function zoom(f,x,y) {
    if(!Number.isFinite(f)||f<=0) return;
    const a=state;
    const zoom=Math.max(.56,Math.min(14,a.zoom*f));
    const k=zoom/a.zoom;
    const rx=Number.isFinite(x)?x-width/2:0;
    const ry=Number.isFinite(y)?y-height*.51:0;
    tween({...a,zoom,tx:a.tx*k,ty:a.ty*k,dx:a.dx*k+rx*(1-k),dy:a.dy*k+ry*(1-k)},0);
  }
  function approach(x,y,zoom,ms){
    const factor=zoom/state.zoom;
    tween({...state,zoom,tx:state.tx*factor,ty:state.ty*factor,
      dx:(width/2+state.dx-x)*factor,dy:(height*.51+state.dy-y)*factor},ms);
  }
  return {approach,view,resize,project,begin,rotate,pan,reframe,spin,advance,zoom,
    overview:ms=>tween({...state,zoom:1,dx:0,dy:0,tx:0,ty:0},ms),
    reset:ms=>tween({...initial},ms),get moving(){return !!goal},get magnification(){return state.zoom}};
}

// Switch as the dust disappears, with a dead band for imprecise pinch gestures.
function galaxyCloseUp(zoom,wasClose) {
  return zoom >= (wasClose ? 3.25 : 3.85);
}

// Pointer samples use event timestamps. Coast uses the frame clock, starting at release.
function galaxyMomentum() {
  const samples=[];
  let coast=null;
  function stop() {
    samples.length=0;
    coast=null;
  }
  function start(x,y,t) {
    stop();
    track(x,y,t);
  }
  function track(x,y,t) {
    if(samples.length && t<=samples.at(-1).t) samples.pop();
    samples.push({x,y,t});
    while(samples.length>2 && samples[1].t<=t-72) samples.shift();
  }
  function velocity(ms) {
    const end=samples.at(-1);
    // Interpolate at a fixed time offset so high-rate mice don't get a shorter history.
    let i=1;
    while(i<samples.length-1 && samples[i].t<end.t-ms) i++;
    const a=samples[i-1], b=samples[i];
    const span=Math.min(end.t-a.t,ms);
    const f=(end.t-span-a.t)/(b.t-a.t);
    const dt=Math.max(8,span);
    return {x:(end.x-a.x-(b.x-a.x)*f)/dt,y:(end.y-a.y-(b.y-a.y)*f)/dt};
  }
  function release(stamp,now,pan=false) {
    if(samples.length<2) return;
    const pause=Math.max(0,stamp-samples.at(-1).t-18);
    const recent=velocity(28), mean=velocity(72);
    samples.length=0;
    const x=.72*recent.x+.28*mean.x,y=.72*recent.y+.28*mean.y;
    const speed=Math.hypot(x,y);
    const top=pan ? 2.6 : 3.6;
    const v=top*Math.tanh(speed/top)*Math.max(0,1-pause/92)**2;
    if(v<.025)return;
    // Quadratic drag reins in fast throws. Linear drag gives the tail a soft landing.
    const tau=pan ? 146 : 420, limit=pan ? 1.35 : 1.65;
    const duration=tau*Math.log((v/.003+v/limit)/(1+v/limit));
    coast={x:x/speed,y:y/speed,start:now,duration,tau,limit,v,offset:0};
  }
  function advance(now,move) {
    if(!coast)return;
    const c=coast;
    const t=Math.max(0,Math.min(now-c.start,c.duration));
    const offset=c.tau*c.limit*Math.log1p(-c.v/c.limit*Math.expm1(-t/c.tau));
    const delta=offset-c.offset;
    c.offset=offset;
    move(c.x*delta,c.y*delta);
    if(t>=c.duration)coast=null;
  }
  return {start,track,release,advance,stop,get active(){return !!coast},
    get endsAt(){return coast ? coast.start+coast.duration : 0}};
}

// Integrate scroll in log magnification. New events update the destination without
// resetting the frame clock. A new direction replaces any unspent motion.
function galaxyZoom(){
  let pending=0, last=null, x,y, response;
  function stop(){pending=0;last=null}
  function push(delta,u,v,ms=86){
    if(!Number.isFinite(delta)||!delta)return;
    if(delta*pending<0)pending=0;
    pending+=delta;
    x=u;y=v;response=ms;
  }
  function advance(now,zoom,apply){
    if(!pending)return;
    const dt=last===null?1000/60:Math.max(0,Math.min(42,now-last));
    last=now;
    pending=Math.max(Math.log(.56/zoom),Math.min(Math.log(14/zoom),pending));
    const limit=dt*.005;
    const change=pending*-Math.expm1(-dt/response);
    let step=Math.max(-limit,Math.min(limit,change));
    if(Math.abs(pending-step)<.00015)step=pending;
    if(step)apply(Math.exp(step),x,y);
    pending-=step;
    if(!pending)stop();
  }
  return {push,advance,stop,get active(){return pending!==0}};
}
