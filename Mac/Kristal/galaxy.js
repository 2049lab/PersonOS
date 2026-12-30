'use strict';

// Cluster membership is explicit. Only references to other cards can create an edge.
function knowledgeGraph(cards) {
  const byID = new Map(), members = new Map(), edges = [];
  for (const card of cards) {
    const key = card.reviewGroup || card.group || '其他';
    if (!members.has(key)) members.set(key, []);
    const node = {card, links: new Set(), index: byID.size};
    members.get(key).push(node);
    byID.set(card.id, node);
  }
  for (const a of byID.values()) {
    const c = a.card;
    for (const id of [...(c.related || []), ...(c.insight?.relatedTopics || [])]) {
      const b = byID.get(id);
      if (!b || a === b || a.links.has(b)) continue;
      a.links.add(b);
      b.links.add(a);
      edges.push([a,b]);
    }
  }

  // Stable positions, with the largest topics distributed around the core.
  const topics = [...members].sort((a,b) => b[1].length-a[1].length);
  const hubs = [], golden = 2.39996323;
  const major = Math.min(6, topics.length);
  topics.forEach(([name,group],i) => {
    const angle = i<major ? (i*2*Math.PI/major+.23) : i*golden;
    const radius = topics.length===1 ? 0 : i<major ? .65+.105*Math.sin(i*5) :
      .94*Math.sqrt(((i-major)*.61803398875+.06)%1);
    let x = radius*Math.cos(angle), y = radius*Math.sin(angle);
    if (i>=major && i<180) {
      let best = -1;
      for (let n=0; n<38; n++) {
        const theta = angle + n*golden, r = .94*Math.sqrt((n+.4)/38);
        const u = r*Math.cos(theta), v = r*Math.sin(theta);
        let score = r*r;
        for (const h of hubs) score = Math.min(score,(h.x-u)**2+(h.y-v)**2);
        if (score>best) { best=score; x=u; y=v; }
      }
    }
    const hub = {name,group,x,y,z:.118*Math.sin(i*7),index:i};
    hubs.push(hub);
    group.sort((a,b)=>b.links.size-a.links.size);
    const spread = Math.min(.7,1.08/Math.sqrt(topics.length)) * (.55+.52*Math.sqrt(group.length/topics[0][1].length));
    group.forEach((p,j)=>{
      const theta = j*golden + i*1.45;
      const r = spread*Math.sqrt((j+.7)/group.length)*(.87+.16*Math.sin(j*17));
      p.hub = hub;
      p.x = x+r*Math.cos(theta);
      p.y = y+r*Math.sin(theta);
      p.z = hub.z + Math.sin(7.7*theta)*.079 + .056*Math.cos(theta);
    });
  });
  const nodes = [...byID.values()].sort((a,b)=>b.links.size-a.links.size);
  return {nodes,edges,hubs,byID};
}

// Keep graph grouping keyed by the original topic even when displaying its fallback name.
function knowledgeTopic(topic, ui) {
  return topic === '其他' ? ui.other ?? topic : topic;
}

function knowledgeSky({cards,ui = {},lookup,read,dismiss,occupied}) {
  const $=id=>document.getElementById(id);
  const root=$('sky'), canvas=$('stars'), ctx=canvas.getContext('2d'), dust=$('dust');
  const sheet=$('sheet'), field=$('finder').querySelector('input'), list=$('suggestions');
  const camera=galaxyOrbit(), momentum=galaxyMomentum(), wheel=galaxyZoom();
  const graph=knowledgeGraph(cards);
  const {nodes,hubs,edges}=graph;
  const reduce=matchMedia('(prefers-reduced-motion: reduce)');
  const clamp=(v,a,b)=>Math.max(a,Math.min(b,v));
  const smooth=v=>{const t=clamp(v,0,1);return t*t*(3-2*t)};
  const dark=matchMedia('(prefers-color-scheme: dark)'), mode=$('mode');
  let day, spinning=!reduce.matches, drawDust;
  try {
    const saved=localStorage.getItem('sky.appearance');
    if(saved==='light'||saved==='dark') mode.value=saved;
    if(!reduce.matches) spinning=localStorage.getItem('sky.spin')!=='off';
  } catch {}
  let width=0,height=0,raf=0,last=0,time=0,hold=0,timer;
  let hover=null,drag=null,selected=null,cluster=null,matches=null,labels=[],active=0;
  let closeUp=false,coastingPan=false,panPlane=1;
  const pan=(dx,dy)=>camera.pan(dx,dy,panPlane);
  const locator=$('locator');
  const stats=document.createElement('div');
  stats.className='sky-stats';
  const totals = [[hubs.length, ui.topics ?? '主题'], [nodes.length, ui.items ?? '卡片'], [edges.length, ui.links ?? '关联']];
  for (const [value, unit] of totals) {
    const count = document.createElement('b');
    count.textContent = value.toLocaleString();
    stats.append(unit + ' ', count, ' ');
  }
  root.append(stats);

  // Bake the diffraction and falloff once. The point of light at the centre stays sub-pixel sharp.
  const palette=['#ffbf80','#93baff','#f89d82','#a5dcff','#c6a7ff','#80e3d9'];
  const inks=['#ae631e','#3e63a5','#b45649','#2b7399','#7057aa','#1d7873'];
  const tone=p=>(p.hub||p).index%palette.length;
  const accent=p=>(day?inks:palette)[tone(p)];
  function sprite(color,major) {
    const image=document.createElement('canvas');
    const r=major?160:44;
    image.width=image.height=r*2;
    const c=image.getContext('2d');
    c.translate(r,r);
    const g=c.createRadialGradient(0,0,0,0,0,r);
    for(const [stop,opacity] of [[0,'ff'],[.064,'ef'],[.13,'83'],[.27,'33'],[.51,'0f'],[1,'00']])
      g.addColorStop(stop,color+opacity);
    c.fillStyle=g;
    c.fillRect(-r,-r,2*r,2*r);
    c.globalCompositeOperation='lighter';
    if(major) {
      const ray=c.createLinearGradient(-r,0,r,0);
      for(const [a,v] of [[0,'00'],[.42,'5c'],[.5,'e8'],[.58,'5c'],[1,'00']])
        ray.addColorStop(a,'#ffffff'+v);
      c.fillStyle=ray;
      for(const length of [1,.53,.28,.28]){
        c.save(); c.scale(length,1);
        c.beginPath(); c.moveTo(-r,0);c.lineTo(0,-2.1);c.lineTo(r,0);c.lineTo(0,2.1);
        c.fill();c.restore();
        c.rotate(length===.53?Math.PI/4:Math.PI/2);
      }
    }
    const core=c.createRadialGradient(0,0,0,0,0,r*(major ? 0.115:.235));
    core.addColorStop(0,'white');core.addColorStop(.5,'#fffffff4');core.addColorStop(1,'#ffffff00');
    c.fillStyle=core;
    c.fillRect(-r,-r,r*2,r*2);
    return image;
  }
  const flares=palette.map(c=>sprite(c,true));
  const sparks=palette.map(c=>sprite(c,false));
  function star(p,size,major,alpha) {
    if(!p.visible||alpha<.015) return;
    const n=tone(p);
    const active=p===(selected||hover);
    if(active)size=Math.max(major?110:42,size*1.22);
    ctx.globalAlpha=clamp(alpha,0,1);
    if(day) {
      if(active||(major&&size>80)){
        const r=active?(major?32:23):size*.22;
        ctx.save();
        ctx.globalAlpha*=active ? .78 : .4;
        ctx.drawImage(clouds[n],p.u-r,p.v-r,r*2,r*2);
        ctx.restore();
      }
      ctx.fillStyle=inks[n];
      ctx.beginPath();
      ctx.arc(p.u,p.v,size*(major ? 0.049:.089),0,Math.PI*2);
      ctx.fill();

    } else {
      const image=major?flares[n]:sparks[n];
      ctx.drawImage(image,p.u-size/2,p.v-size/2,size,size);
    }
  }
  function label(p,alpha,priority=false) {
    if(!p.visible||alpha<.08||p.v<50||p.v>height-6||p.u<6||p.u>width-6) return;
    const major=!!p.group;
    if(labels.some(l=>l.p===p))return;
    const text=knowledgeTopic(p.name,ui)||p.card.title;
    ctx.font=(major&&priority?'600 15px':major?'550 13px':priority?'550 13px':'450 12.5px')+' -apple-system,"PingFang SC",sans-serif';
    const w=Math.min(width-32,ctx.measureText(text).width+16);
    const x=clamp(p.u,w/2+6,width-w/2-6),y=p.v+(p.v>height-42?-19:major?19:15);
    if(selected&&cardBounds&&x+w/2>cardBounds.left-10&&x-w/2<cardBounds.right+10&&
        y>cardBounds.top-15&&y<cardBounds.bottom+15)return;
    if(!locator.hidden&&x-w/2<270&&y>height-98) return;
    if(!priority&&camera.magnification<1.5&&x-w/2<222&&y>height-48)return;
    if(labels.some(l=>Math.abs(l.x-x)<(l.w+w)/2+6&&Math.abs(l.y-y)<25)) return;
    labels.push({p,x,y,w});
    ctx.globalAlpha=alpha;
    // Align glyphs to backing pixels without snapping the points themselves.
    const dpr=canvas.width/width;
    const tx=Math.round(x*dpr)/dpr,ty=Math.round(y*dpr)/dpr;
    ctx.strokeStyle=day?'#fffc':'#080a13b0';
    ctx.lineWidth=day?1.5:2.5;
    ctx.lineJoin='round';
    ctx.strokeText(text,tx,ty,w-10);
    ctx.fillStyle=p===hover?accent(p):day?'#202738':major||priority?'#fffaf6':'#e1e4ef';
    ctx.fillText(text,tx,ty,w-10);
  }
  // Reveal only neighbours of an inspected card, in perspective. No decorative graph edges.
  function connections(p,v) {
    if(!p?.links||!p.visible) return;
    const neighbours=[...p.links].filter(b=>b.visible)
      .sort((a,b)=>Math.hypot(a.u-p.u,a.v-p.v)-Math.hypot(b.u-p.u,b.v-p.v));
    for(const b of neighbours.slice(0,5)){
      const dx=b.u-p.u,dy=b.v-p.v,length=Math.hypot(dx,dy);
      if(length<14) continue;
      const bend=Math.min(38,length*.13);
      const mid={x:(p.x+b.x)/2,y:(p.y+b.y)/2,z:(p.z+b.z)/2+bend/v.size};
      camera.project(mid,v);
      const gradient=ctx.createLinearGradient(p.u,p.v,b.u,b.v);
      const color=accent(p);
      gradient.addColorStop(0,color+'ed');
      gradient.addColorStop(.48,color+'47');
      gradient.addColorStop(1,color+'9a');
      ctx.strokeStyle=gradient;
      ctx.lineWidth=.82;
      ctx.globalAlpha=clamp(.95-length/width,.23,.9);
      ctx.beginPath();ctx.moveTo(p.u,p.v);
      ctx.quadraticCurveTo(mid.u,mid.v,b.u,b.v);ctx.stroke();
    }
  }
  // Work in projected space. A topic's members can be on screen while its centre is not.
  const overview=locator.querySelector('canvas').getContext('2d');
  const regionName=$('regionName'),regionMode=$('regionMode');
  let nearby=null;
  function projectScene(v){
    for(const p of hubs)camera.project(p,v);
    for(const p of nodes)camera.project(p,v);
  }
  function region(v){
    if(!hubs.length)return null;
    const local=v.zoom>1.85;
    if(!local){
      nearby=null;
      if(Math.abs(v.x+v.tx-width/2)<width*.24&&Math.abs(v.y+v.ty-height*.51)<height*.24)return null;
    }
    let nearest=null,best=Infinity;
    function score(p){
      const x=(p.u-width/2)/width, y=(p.v-height*.51)/height;
      const d=x*x+y*y;
      if(d<best){nearest=p;best=d}
      return d;
    }
    for(const h of hubs){
      h.distance=score(h);
      for(const n of h.group)h.distance=Math.min(h.distance,score(n)+.012);
    }
    // Keep a real point within reach, even after a throw into the outskirts.
    if(best>.1&&!camera.moving&&!selected){
      const k=1-Math.sqrt(.1/best);
      const x=(width/2-nearest.u)*k,y=(height*.51-nearest.v)*k;
      // Reverse excess camera travel too, so holding against an edge cannot shear the layers apart.
      if(drag?.pan||(momentum.active&&coastingPan))camera.pan(x,y,nearest.factor);
      else camera.reframe(x,y);
      Object.assign(v,camera.view(time));
      projectScene(v);
    }
    if(!local)return null;
    if(cluster&&(camera.moving||cluster.distance<.046))return cluster;
    if(cluster){nearby=cluster;cluster=null}
    let candidate=hubs[0];
    for(const h of hubs)if(h.distance<candidate.distance)candidate=h;
    if(!nearby||(!nearby.visible&&!nearby.group.some(p=>p.visible))||
        candidate.distance+.016<nearby.distance)nearby=candidate;
    return nearby;
  }
  function drawLocator(v,topic){
    locator.hidden=!topic||occupied()||!!matches;
    if(locator.hidden)return;
    // Fit both the projected galaxy and the viewport, including at oblique angles.
    const ox=v.x+v.tx,oy=v.y+v.ty;
    let rx=Math.max(v.size,ox,width-ox),ry=Math.max(v.size*.6,oy,height-oy);
    for(const p of nodes){
      rx=Math.max(rx,Math.abs(p.u-ox));
      ry=Math.max(ry,Math.abs(p.v-oy));
    }
    const scale=Math.min(42/rx,26/ry);
    const cx=49-ox*scale,cy=31-oy*scale;
    const text=v.zoom.toFixed(1)+'×  ·  '+((drag?.pan??closeUp)?(ui.pan ?? '平移'):(ui.rotate ?? '旋转'));
    const name=knowledgeTopic(topic.name,ui);
    if(regionName.textContent!==name)regionName.textContent=name;
    if(regionMode.textContent!==text)regionMode.textContent=text;
    const map=overview;
    map.setTransform(2,0,0,2,0,0);
    map.clearRect(0,0,98,62);
    map.fillStyle=day?'#52658d66':'#c5d7f666';
    for(const n of nodes){
      const x=cx+n.u*scale,y=cy+n.v*scale;
      map.fillRect(x-.5,y-.5,1,1);
    }
    for(const h of hubs){
      map.fillStyle=accent(h);
      map.beginPath();
      map.arc(cx+h.u*scale,cy+h.v*scale,h===topic?2.35:1,0,Math.PI*2);
      map.fill();
    }
    const w=Math.max(6,width*scale),h=Math.max(5,height*scale);
    const x=cx+width*scale/2-w/2,y=cy+height*scale/2-h/2;
    map.beginPath();
    map.roundRect(x,y,w,h,1.5);
    map.fillStyle=accent(topic)+'23';
    map.fill();
    map.strokeStyle=accent(topic);
    map.lineWidth=1.1;
    map.stroke();
  }

  // Broad, unlabelled light follows the plane of the galaxy after individual dust points fade.
  function haze(color){
    const c=document.createElement('canvas');
    c.width=c.height=256;
    const g=c.getContext('2d');
    const ink=g.createRadialGradient(128,128,0,128,128,128);
    ink.addColorStop(0,color);
    ink.addColorStop(.45,color+'8c');
    ink.addColorStop(1,color+'00');
    g.fillStyle=ink;g.fillRect(0,0,256,256);
    return c;
  }
  const clouds=palette.map(haze);
  function skyLight(v,topic,opacity){
    if(opacity<=0)return;
    const m=v.rotation;
    const angle=Math.atan2(-m[6],m[7]);
    const extent=Math.max(width,height);
    ctx.save();
    ctx.globalAlpha=opacity*(day ? .24 : .16);
    ctx.globalCompositeOperation=day?'source-over':'lighter';
    const ax=clamp(topic.u,-width*.15,width*1.15);
    const ay=clamp(topic.v,-height*.15,height*1.15);
    ctx.translate(ax,ay);
    ctx.rotate(angle);
    ctx.drawImage(clouds[tone(topic)],-extent*.77,-extent*.25,extent*1.55,extent*.5);
    ctx.globalAlpha*=.47;
    const veil=clouds[tone(topic)];
    ctx.drawImage(veil,-extent*.95,-extent*.44,extent*1.48,extent*.55);
    ctx.drawImage(veil,-extent*.35,-extent*.03,extent*1.16,extent*.44);
    ctx.restore();
  }

  // Let the old neighbourhood recede before replacing its captions.
  let current=null,departing=null,changedAt=0;
  function blendTopic(topic,now) {
    if(current!==topic){
      departing=topic&&!reduce.matches?current:null;
      current=topic;
      changedAt=now;
    }
    if(!departing)return 1;
    const blend=smooth((now-changedAt)/210);
    if(blend>=1||reduce.matches){departing=null;return 1}
    request();
    return blend;
  }
  function captions(topic,alpha){
    label(topic,alpha,true);
    const budget=clamp(Math.floor(width*height/66500),6,11);
    for(const p of topic.group){
      if(labels.length>=budget+1)break;
      label(p,alpha*clamp(.94+.18*p.depth,.7,1));
    }
  }
  function paint(now) {
    const v=camera.view(time),z=v.zoom,detail=smooth((z-1)/2.65);
    const fade=1-smooth((z-1)/2.85);
    closeUp=galaxyCloseUp(z,closeUp);
    projectScene(v);
    const regionTopic=region(v);
    const topic=regionTopic&&selected?selected.hub:regionTopic;
    const mix=blendTopic(topic,now);
    const detailWeight=topic?smooth((z-1.85)/.86):0;
    const weight=h=>detailWeight*(h===topic?mix:h===departing?1-mix:0);
    const color=selected||topic;
    const tint=color?accent(color):day?'#4771ba':'#acc6fa';
    if(root.style.getPropertyValue('--tone')!==tint)root.style.setProperty('--tone',tint);
    drawLocator(v,topic);
    if(!locator.hidden)locator.style.opacity=String(smooth((z-1.85)/.44));
    stats.style.opacity=occupied()?"0":String(1-smooth((z-1.03)/.44));
    dust.style.opacity=String(fade*(day ? 0.62:1));
    if(drawDust&&fade>.001) drawDust(v,day);
    ctx.clearRect(0,0,width,height);
    const strength=smooth((z-2.1)/1.75);
    if(departing)skyLight(v,departing,strength*(1-mix));
    if(topic)skyLight(v,topic,strength*mix);
    const focus=selected||hover;
    const muted=occupied()||matches?1:detailWeight;
    const results=matches?new Set(matches):null;
    connections(focus,v);
    ctx.globalCompositeOperation=day?'source-over':'lighter';
    for(const p of nodes) {
      if(!p.visible)continue;
      const bright=focus===p||focus?.links?.has(p)||results?.has(p.card);
      const member=weight(p.hub);
      const depth=clamp(p.factor**1.5,.58,1.75);
      const pulse=.92+.08*Math.sin(time*.0019+p.index*53);
      const size=(8+Math.min(9,p.links.size)*.68+detail*13)*depth;
      const intensity=detail*.33+pulse*(.67+p.depth*.34);
      const rest=intensity*(focus&&!muted ? .55 : 1-.76*muted);
      const opacity=rest+(clamp(.94+p.depth*.42,.57,1)-rest)*member;
      const sameGroup=focus===p.hub;
      star(p,bright?Math.max(25,size):size*(1+.22*member),false,bright ? 1 : sameGroup ? .78 : opacity);
    }
    const limit=Math.min(10,6+Math.max(0,z-1)*4);
    for(const p of hubs){
      const power=p===focus?1:Math.max(detailWeight,smooth(limit-p.index));
      const size=(16+power*74)*p.factor*(1+.037*Math.sin(time*.0014+p.index));
      const prominent=weight(p);
      const base=size*(1-.43*muted);
      const radius=base+(128*clamp(p.factor,.75,1.4)-base)*prominent;
      const opacity=(.55+.45*power)*(1-muted)+.38*muted+.62*prominent;
      star(p,radius,power>.16,p===focus?1:opacity);
    }
    ctx.globalCompositeOperation='source-over';
    labels=[];
    ctx.textAlign='center';ctx.textBaseline='middle';
    if(hover&&hover!==selected&&!selected)label(hover,1,true);
    if(results){
      for(const card of results)label(graph.byID.get(card.id),1,true);
    }else if(selected){
      for(const p of [...selected.links].slice(0,6))label(p,.85);
    }else{
      if(topic){
        if(mix<.5)captions(departing,detailWeight*(1-2*mix));
        else captions(topic,detailWeight*(2*mix-1));
        const others=hubs.filter(h=>h!==topic&&h!==departing&&h.visible).sort((a,b)=>a.distance-b.distance);
        for(const h of others.slice(0,2))label(h,.57*mix*detailWeight);
      }
      for(const p of hubs)if(p!==hover&&p.index<limit)
        label(p,(1-detailWeight)*smooth(limit-p.index)*clamp(.94+.26*p.depth,.66,1));
      let budget=Math.min(5,Math.max(0,Math.floor((z-1.17)*6)));
      for(const p of nodes){
        if(detailWeight===1)break;
        if(!p.visible||p===hover)continue;
        if(budget<=0&&nodes.length>8)break;
        const old=labels.length;
        label(p,(1-detailWeight)*(nodes.length<=8?1:smooth((z-1.15)/.85)*clamp(.85+.24*p.depth,.58,1)));
        if(old!==labels.length)budget--;
      }
    }
    ctx.globalAlpha=1;
    $('minus').disabled=z<=.56;
    $('plus').disabled=z>=14;
  }

  let cardBounds=null;
  function place(){
    if(!selected||sheet.hidden||!width)return;
    const w=sheet.offsetWidth,h=sheet.offsetHeight;
    const centered=sheet.classList.contains('expanded')||width<w+80;
    const gap=24, right=selected.u<width/2;
    const x=centered?(width-w)/2:clamp(right?selected.u+gap:selected.u-w-gap,14,width-w-14);
    const y=centered?(height-h)/2:clamp(selected.v-h*.44,63,height-h-18);
    cardBounds={left:x,top:y,right:x+w,bottom:y+h};
    sheet.style.left=Math.round(x)+'px';
    sheet.style.top=Math.round(y)+'px';
    request();
    sheet.style.transformOrigin=clamp(selected.u-x,0,w)+'px '+clamp(selected.v-y,0,h)+'px';
  }
  function select(p){
    selected=p;
    hover=null;
    if(!drag){momentum.stop();wheel.stop()}
    hold=performance.now()+1200;
    if(p){
      if(field.value){field.value='';search()}
      if(cluster!==p.hub)cluster=null;
      camera.begin();
      camera.project(p,camera.view(time));
      if(!p.visible||p.v<60||p.v>height-25) {
        camera.reframe(width*.38-p.u,height*.48-p.v);
        camera.project(p,camera.view(time));
      }
      sheet.style.setProperty('--accent',accent(p));
      place();
    }
    request();
  }
  function request(){
    if(!raf&&width&&height&&!root.hidden&&!document.hidden)raf=requestAnimationFrame(frame);
  }
  function frame(now){
    raf=0;
    if(root.hidden||document.hidden)return;
    const dt=last?clamp(now-last,0,50):0;
    const auto=spinning&&!hover&&!drag&&!matches&&!occupied()&&!wheel.active&&!camera.moving&&camera.magnification<1.85;
    if(wheel.active){
      wheel.advance(now,camera.magnification,camera.zoom);
      if(camera.magnification<=1.65)cluster=null;
    }else if(camera.moving)camera.advance(now);
    else {
      const gliding=momentum.active;
      if(gliding)momentum.advance(now,coastingPan?pan:camera.rotate);
      if(auto&&now>=hold){
        // Full display cadence while gliding. Ease back into the slower idle animation.
        if(!gliding&&last&&dt<30){request();return}
        camera.spin(dt*smooth((now-hold)/750));
        time+=dt;
      }
    }
    last=now;
    paint(now);
    if(wheel.active||camera.moving||momentum.active||(auto&&now>=hold))request();
    else if(!drag&&spinning&&!hover&&!matches&&!occupied()&&camera.magnification<1.85){
      clearTimeout(timer);
      timer=setTimeout(request,Math.max(0,hold-now)+16);
    }
  }

  function pick(x,y){
    const label=labels.find(l=>Math.abs(x-l.x)<l.w/2&&Math.abs(y-l.y)<11);
    if(label)return label.p;
    let nearest=null,best=100;
    for(const p of hubs)if(p.visible){
      const d=(p.u-x)**2+(p.v-y)**2;
      if(d<best){best=d;nearest=p}
    }
    for(const p of nodes)if(p.visible){
      const d=(p.u-x)**2+(p.v-y)**2;
      if(d<best){best=d;nearest=p}
    }
    return nearest;
  }
  function open(p){
    if(!p){if(!dismiss())cluster=null;return}
    if(p.card){read(p.card);return}
    dismiss();
    // Approach the cluster in the scene without opening a second navigation surface.
    const v=camera.view(time);
    cluster=p;
    const radius=p.group.reduce((r,n)=>Math.max(r,Math.hypot(n.u-p.u,n.v-p.v)),1);
    const factor=clamp(Math.min(width*.38,height*.39)/radius,1.25,5.3);
    camera.approach(p.u,p.v,Math.min(14,Math.max(4,v.zoom*factor)),reduce.matches?0:510);
    hover=null;
    request();
  }
  canvas.onpointerdown=e=>{
    if(e.button!==0||drag)return;
    canvas.setPointerCapture(e.pointerId);
    wheel.stop();
    const topic=cluster||nearby;
    camera.begin(topic?.depth);
    // Latch the mode on press. Changing modifiers or crossing a threshold can't flip a drag.
    drag={x:e.clientX,y:e.clientY,pan:e.shiftKey||(closeUp&&!e.altKey),moved:false,
      id:e.pointerId,target:pick(e.clientX,e.clientY)};
    panPlane=drag.target?.factor??topic?.factor??1;
    hover=null;
    momentum.start(drag.x,drag.y,e.timeStamp);
    canvas.style.cursor='grabbing';
  };
  function moveDrag(e) {
    const dx=e.clientX-drag.x,dy=e.clientY-drag.y;
    if(!drag.moved&&Math.hypot(dx,dy)<3)return;
    if(!drag.moved){
      dismiss();
      drag.moved=true;
    }
    if(drag.pan)pan(dx,dy);
    else camera.rotate(dx,dy);
    if(dx||dy)momentum.track(e.clientX,e.clientY,e.timeStamp);
    drag.x=e.clientX;drag.y=e.clientY;
  }
  canvas.onpointermove=e=>{
    if(drag){
      if(e.pointerId!==drag.id)return;
      moveDrag(e);
    }else{
      if(wheel.active||camera.moving||momentum.active||occupied())return;
      const p=pick(e.clientX,e.clientY);
      if(hover===p)return;
      hover=p;
      canvas.style.cursor=p?'pointer':'grab';
    }
    request();
  };
  function finish(e){
    if(!drag||e.pointerId!==drag.id)return;
    if(e.type==='pointerup')moveDrag(e);
    const d=drag,now=performance.now();
    drag=null;
    hold=now+1100;
    canvas.style.cursor='grab';
    if(e.type==='pointerup'){
      if(!d.moved)open(d.target);
      else if(!reduce.matches){
        coastingPan=d.pan;
        momentum.release(e.timeStamp,now,d.pan);
        if(momentum.active)hold=Math.max(now+350,momentum.endsAt-650);
      }
    }
    request();
  }
  canvas.onpointerup=canvas.onpointercancel=canvas.onlostpointercapture=finish;
  canvas.onpointerleave=()=>{hover=null;request()};
  function zoom(delta,x,y,response){
    if(drag||!delta||!Number.isFinite(delta))return;
    if(occupied())dismiss();
    if(camera.moving)camera.begin();
    hover=null;
    momentum.stop();
    hold=performance.now()+1300;
    if(reduce.matches)camera.zoom(Math.exp(delta),x,y);
    else wheel.push(delta,x,y,response);
    request();
  }
  let pinch=0;
  canvas.addEventListener('wheel',e=>{
    e.preventDefault();
    if(pinch)return;
    const rate=e.ctrlKey ? .009 : e.deltaMode===1 ? .068 : e.deltaMode===2 ? .33 : .002;
    zoom(-clamp(e.deltaY*rate,-.36,.36),e.clientX,e.clientY,e.ctrlKey?31:86);
  },{passive:false});
  canvas.addEventListener('gesturestart',e=>{
    e.preventDefault();
    wheel.stop();
    pinch=1;
  });
  canvas.addEventListener('gesturechange',e=>{
    e.preventDefault();
    if(!(e.scale>0))return;
    zoom(Math.log(e.scale/(pinch||1)),e.clientX,e.clientY,28);
    pinch=e.scale;
  });
  canvas.addEventListener('gestureend',()=>{pinch=0});
  $('plus').onclick=()=>zoom(Math.log(1.48));
  $('minus').onclick=()=>zoom(-Math.log(1.48));
  locator.onclick=()=>{
    hover=cluster=nearby=null;
    momentum.stop();wheel.stop();
    camera.overview(reduce.matches?0:470);
    canvas.focus({preventScroll:true});
    request();
  };
  $('fit').onclick=()=>{
    dismiss();
    hover=null;
    momentum.stop();
    wheel.stop();
    cluster=nearby=null;
    camera.reset(reduce.matches?0:460);
    request();
  };
  function switches() {
    day=mode.value==='auto'?!dark.matches:mode.value==='light';
    document.body.classList.toggle('day',day);
    document.documentElement.style.colorScheme=day?'light':'dark';
    if(selected)sheet.style.setProperty('--accent',accent(selected));
    const button=$('spin');
    button.title=spinning?(ui.pause ?? '暂停旋转'):(ui.spin ?? '开始旋转');
    button.setAttribute('aria-label',button.title);
    button.children[0].toggleAttribute('hidden',!spinning);
    button.children[1].toggleAttribute('hidden',spinning);
    request();
  }
  mode.onchange=()=>{
    try{localStorage.setItem('sky.appearance',mode.value)}catch{}
    switches();
  };
  dark.onchange=()=>{if(mode.value==='auto')switches()};
  $('spin').onclick=()=>{
    spinning=!spinning;
    momentum.stop();
    if(spinning && camera.magnification>=1.85) $('fit').click();
    try{localStorage.setItem('sky.spin',spinning?'on':'off')}catch{}
    switches();
  };
  reduce.onchange=e=>{
    spinning=!e.matches;
    if(e.matches){momentum.stop();wheel.stop();camera.advance(Infinity)}
    switches();
  };

  function highlight(i) {
    active=i;
    [...list.children].forEach((row,j)=>row.setAttribute('aria-selected',String(j===i)));
    field.setAttribute('aria-activedescendant','result-'+i);
  }
  function search() {
    matches=field.value.trim()?lookup(field.value).slice(0,8):null;
    list.hidden=!matches;
    field.setAttribute('aria-expanded',String(!!matches));
    field.removeAttribute('aria-activedescendant');
    list.replaceChildren();
    if(matches) {
      if(!matches.length) list.textContent=(ui.noMatch ?? '没有匹配的知识');
      matches.forEach((card,i)=>{
        const row=document.createElement('div'), sub=document.createElement('small');
        row.textContent=card.title;row.dataset.id=card.id;
        sub.textContent=knowledgeTopic(card.reviewGroup,ui);
        row.id='result-'+i; row.setAttribute('role','option');row.append(sub);
        row.onpointerenter=()=>highlight(i);
        row.onpointerdown=e=>e.preventDefault();
        row.onclick=()=>read(card,field.value);
        list.append(row);
      });
      if(matches.length) highlight(0);
    }
    request();
  }
  field.onfocus=()=>{if(occupied()){dismiss();field.focus()}};
  field.oninput=search;
  field.onblur=()=>{field.value='';search()};
  function focus() {field.focus();field.select()}
  function key(e) {
    if(e.key==='Escape') {
      if(matches) {field.value='';search()}
      else {field.blur();$('fit').click()}
    } else if(e.target===field) {
      if(!matches?.length) return;
      if(e.key==='Enter') read(matches[active],field.value);
      if(e.key==='ArrowDown'||e.key==='ArrowUp') {
        e.preventDefault();
        highlight((active+(e.key==='ArrowDown'?1:-1)+matches.length)%matches.length);
        list.children[active].scrollIntoView({block:'nearest'});
      }
    }
    else if(e.key==='+'||e.key==='=') $('plus').click();
    else if(e.key==='-') $('minus').click();
    else if(e.key==='0') $('fit').click();
    else if(e.key===' ' && e.target===canvas) {e.preventDefault();$('spin').click()}
  }

  function resize() {
    if(root.hidden) return;
    width=root.clientWidth;height=root.clientHeight;
    if(!width||!height) return;
    const unit=devicePixelRatio;
    camera.resize(width,height);
    if(selected){camera.project(selected,camera.view(time));place()}
    canvas.width=Math.round(width*unit);canvas.height=Math.round(height*unit);
    ctx.setTransform(unit,0,0,unit,0,0);
    request();
  }
  new ResizeObserver(resize).observe(root);
  document.addEventListener('visibilitychange',()=>{
    if(document.hidden) {
      cancelAnimationFrame(raf);raf=0;clearTimeout(timer);
      momentum.stop();wheel.stop();pinch=0;drag=hover=null;canvas.style.cursor='grab';
    }
    else {last=0;request()}
  });
  dust.addEventListener('webglcontextlost',e=>{e.preventDefault();drawDust=null});
  dust.addEventListener('webglcontextrestored',()=>{drawDust=makeStardust(dust);request()});
  function show() {
    root.hidden=false;
    if(drawDust===undefined) drawDust=makeStardust(dust);
    last=0;
    hover=null;drag=null;
    document.title=ui.galaxy ?? '知识星云';
    resize();
    switches();
  }
  return {show,focus,key,select,place,node:id=>graph.byID.get(id)};
}
