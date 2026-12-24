import assert from 'node:assert/strict';
import fs from 'node:fs';
import vm from 'node:vm';

const source=fs.readFileSync(new URL('../Mac/Kristal/orbit.js',import.meta.url),'utf8');
const make=vm.runInNewContext(source+'\ngalaxyOrbit',{performance});
for(const zoom of [1,2.1,5,12]){
  const camera=make();
  camera.resize(960,640);
  camera.zoom(zoom);
  const m=camera.view(0).rotation;
  const front={x:m[2]*.4,y:m[5]*.4,z:m[8]*.4};
  camera.project(front,camera.view(0));
  const {u,v}=front;
  camera.begin();
  camera.rotate(16,10);
  camera.project(front,camera.view(0));
  assert.ok(front.u>u && front.v>v,'near layer must follow the pointer');
  assert.notDeepEqual(camera.view(0).rotation,m,'all magnifications must rotate');
  camera.rotate(-16,-10);
  camera.project(front,camera.view(0));
  assert.ok(Math.hypot(front.u-u,front.v-v)<1e-7);
  camera.pan(75,-40);
  camera.begin();
  const before=camera.view(0);
  camera.rotate(-9,7);
  assert.notDeepEqual(before.rotation,camera.view(0).rotation);
  const p={x:.06,y:.17,z:-.13};
  camera.project(p,camera.view(0));
  const x=p.u, y=p.v;
  camera.zoom(.82,x,y);
  camera.project(p,camera.view(0));
  assert.ok(Math.hypot(x-p.u,y-p.v)<1e-7);
  camera.approach(p.u,p.v,zoom,0);
  camera.begin(p.depth);
  camera.rotate(116,200);
  camera.project(p,camera.view(0));
  assert.ok(Math.hypot(p.u-480,p.v-640*.51)<1e-7,'keep the focused topic centered while rotating');
}
console.log('PASS screen-space orbit, reversible drag, off-axis zoom, cursor anchoring');

// Use real milliseconds throughout. Mouse sampling and display refresh are independent.
const glide=vm.runInNewContext(source+'\ngalaxyMomentum');
function flick(v, hz=120, pause=0) {
  const m=glide();
  m.start(0,0,0);
  for(let i=1;i<=hz/5;i++){
    const t=1000*i/hz;
    m.track(v*t,-v*t/2,t);
  }
  m.release(200+pause,0);
  return m;
}
function travel(m, ms, fps=60){
  let x=0,y=0;
  const move=(dx,dy)=>{x+=dx;y+=dy};
  for(let t=1000/fps;t<ms;t+=1000/fps) m.advance(t,move);
  m.advance(ms,move);
  assert.ok(Math.abs(y+x/2)<1e-7,'coast in the direction of the drag');
  return x;
}
const slow=travel(flick(.12),3000);
const normal=travel(flick(.8),3000);
const fast=travel(flick(2),3000);
assert.ok(slow>30 && normal>185 && normal<325 && fast>normal && fast<600);
assert.ok(travel(flick(.8),16)>11,'release should preserve velocity');
for(const hz of [30,60,120,240]){
  assert.ok(Math.abs(travel(flick(.8,hz),3000,hz)-normal)<.01,'sampling must not change distance');
}
const held=flick(.8,120,140);
assert.equal(held.active,false,'holding still before release stops rotation');
const caught=flick(.8);
const first=travel(caught,100);
const second=travel(caught,200);
assert.ok(first>second && second>0);
caught.start(20,10,230);
assert.equal(travel(caught,800),0,'a second press must catch a spinning disk');
const reversed=glide();
reversed.start(0,0,0);
reversed.track(100,0,90);
reversed.track(60,0,130);
reversed.release(132,132);
let dx=0;
reversed.advance(160,x=>dx+=x);
assert.ok(dx<0,'track a last-moment change of direction');
console.log('PASS slow, medium and fast glide, frame rate independence, reversal, hold and catch');
const near=vm.runInNewContext(source+'\ngalaxyCloseUp');
assert.equal(near(3.6,false),false);
assert.equal(near(4,false),true);
assert.equal(near(3.6,true),true);
assert.equal(near(3,true),false);
const pan=glide();
pan.start(0,0,0);
pan.track(40,0,50);
pan.release(50,50,true);
let offset=0;
pan.advance(2000,x=>offset+=x);
assert.ok(!pan.active && offset>48 && offset<125,'pan should glide briefly then settle');
console.log('PASS close-up switch, stable threshold and short pan glide');

for(const zoom of [1,4,12]){
  const c=make();
  c.resize(960,640);
  c.zoom(zoom);
  const m=c.view(0).rotation;
  const probes=[.65,.25,-.65].map(z=>({x:m[2]*z,y:m[5]*z,z:m[8]*z}));
  const project=()=>probes.forEach(p=>c.project(p,c.view(0)));
  project();
  const [front,target,back]=probes;
  const {u,v}=target;
  c.pan(100,-50,target.factor);
  project();
  assert.ok(front.u>target.u && back.u<target.u && front.v<target.v && back.v>target.v,
    'translation must produce motion parallax');
  assert.ok(Math.hypot(target.u-u-100,target.v-v+50)<1e-7,'dragged depth must track the pointer');
  c.zoom(.74,target.u,target.v);
  project();
  assert.ok(Math.hypot(target.u-u-100,target.v-v+50)<1e-7);
  c.approach(target.u,target.v,zoom,0);
  c.begin(target.depth);
  c.rotate(40,-64);
  project();
  assert.ok(Math.hypot(target.u-u,target.v-v)<1e-7,'keep focus when orbiting after translation');
  const rotation=c.view(0).rotation;
  c.overview(200);
  c.advance(Infinity);
  assert.equal(c.magnification,1);
  c.view(0).rotation.forEach((v,i)=>assert.ok(Math.abs(v-rotation[i])<1e-7));
  const origin={x:0,y:0,z:0};
  c.project(origin,c.view(0));
  assert.ok(Math.hypot(origin.u-u,origin.v-v)<1e-7);
}
console.log('PASS depth-dependent motion, focal lock, return to overview at the same orientation');

// A wheel burst may arrive before every animation frame. It must never keep restarting a tween.
const zoomFilter=vm.runInNewContext(source+'\ngalaxyZoom');
for(const fps of [30,60,120]){
  const controller=zoomFilter();
  const c=make();
  c.resize(1000,650);
  const pin={x:.26,y:-.29,z:.12};
  c.project(pin,c.view(0));
  const {u,v}=pin;
  const advance=t=>controller.advance(t,c.magnification,c.zoom);
  for(let i=1;i<=fps;i++){
    const before=c.magnification;
    controller.push(1.5/fps,u,v);
    advance(i*1000/fps);
    assert.ok(c.magnification>before,'continuous input must move on each frame');
    c.project(pin,c.view(0));
    assert.ok(Math.hypot(pin.u-u,pin.v-v)<.001);
  }
  for(let t=1000;t<2050;t+=1000/fps)advance(t);
  assert.ok(!controller.active&&Math.abs(Math.log(c.magnification)-1.5)<1e-5);
  controller.push(.4,u,v);
  advance(2200);
  const turn=c.magnification;
  controller.push(-.12,u,v);
  advance(2216);
  assert.ok(c.magnification<turn,'reversal must cancel pending forward travel');
  controller.stop();
  assert.equal(controller.active,false);
}
console.log('PASS sustained wheel input, cursor lock, rate independence, immediate reversal');
