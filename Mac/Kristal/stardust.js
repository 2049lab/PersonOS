'use strict';

// The volume never contains application data. Its vertices stay on the GPU as the camera moves.
function makeStardust(surface) {
  const gl = surface.getContext('webgl2', {alpha: false, antialias: false, depth: false, powerPreference: 'low-power'});
  if (!gl) return null;

  const vertex = `#version 300 es
    in vec3 position;
    in vec4 light;
    uniform mat3 camera, background;
    uniform vec2 screen, center, travel;
    uniform float distanceToEye;
    uniform int field;
    uniform float pixel, zoom, time;
    out vec3 radiance;
    uniform bool day;
    void main() {
      bool distant = gl_VertexID >= field;
      vec3 p = (distant ? background : camera) * position;
      float depth = distant ? .3*p.z : p.z;
      float perspective = distanceToEye/max(1.2,distanceToEye-depth);
      vec2 offset = center + (p.xy*screen + travel)*perspective;
      if (distant) offset = center*.20 + (p.xy*screen/pow(zoom,.84) + travel*.12)*perspective;
      gl_Position = vec4(offset, 0., 1.);
      float size = light.a * pixel * perspective;
      if (!distant) size *= light.a>7. ? pow(zoom,.68) : pow(zoom,.34);
      gl_PointSize = clamp(size, 1.2, 128.);
      float pulse = light.a < 4. ? 1. + .32*sin(time * (1. + position.z*.32) + position.x*751. + position.z*56.) : 1.;
      radiance = light.rgb * min(1., size/1.2) * pulse * clamp(.94+.49*depth,.4,1.26);
      if (day) {
        float r = length(position.xy);
        vec3 ink = mix(vec3(.015,.43,.88),vec3(.77,.59,.12),smoothstep(.28,.93,r));
        float pigment = max(radiance.r,radiance.b) * (light.a>7. ? .94 : 1.28);
        radiance = distant ? radiance*.17 : ink*pigment*smoothstep(.04,.18,r);
      }
    }`;
  const fragment = `#version 300 es
    precision mediump float;
    in vec3 radiance;
    out vec4 color;
    void main() {
      vec2 d = gl_PointCoord * 2. - 1.;
      float a = max(0., 1.-dot(d,d));
      vec3 energy = radiance * a*a*a;
      color = vec4(energy, 1.);
    }`;

  const program = gl.createProgram();
  for (const [type, code] of [[gl.VERTEX_SHADER,vertex],[gl.FRAGMENT_SHADER,fragment]]) {
    const shader = gl.createShader(type);
    gl.shaderSource(shader,code);
    gl.compileShader(shader);
    gl.attachShader(program, shader);
    gl.deleteShader(shader);
  }
  gl.linkProgram(program);
  if (!gl.getProgramParameter(program,gl.LINK_STATUS)) return null;
  gl.useProgram(program);
  const uniform = key => gl.getUniformLocation(program, key);
  const u = Object.fromEntries(['distanceToEye','camera','background','field','screen','center','travel','day','zoom','pixel','time'].map(key => [key,uniform(key)]));
  // Allocate once, including space for the occasional second halo on a distant star.
  const arms=6400,bulge=23000,halo=2400,background=4700;
  const vertices=new Float32Array((arms*12+bulge+halo+background*2)*7);
  let cursor=0;
  let seed = 913;
  const rand = () => (seed = Math.imul(seed,1664525)+1013904223 >>> 0) / 4294967296;
  const gaussian = () => rand()+rand()+rand()+rand()+rand()+rand()-3;
  const ice = [.53,.69,1], pearly = [1,.9,.77], gold = [1,.70,.43], amber = [1,.48,.22];
  function star(x,y,z,color,brightness,size) {
    vertices[cursor++]=x;vertices[cursor++]=y;vertices[cursor++]=z;
    for(let i=0;i<3;i++)vertices[cursor++]=color[i]*brightness;
    vertices[cursor++]=size;
  }
  // Logarithmic arms with a diffuse, much fainter companion on the trailing side.
  // Keep families of stars together in 3D, leaving dark dust lanes between them.
  for (let i=0; i<arms; i++) {
    const r = .054 + rand() * 1.075;
    const arm = i%4;
    const lane = rand();
    const stream = lane<.45 ? 0 : lane<.68 ? .41 : -.23;
    const offset=stream*(1+.24*Math.sin(r*12+arm));
    const angle = 3.57*Math.log(r+.16) + arm*Math.PI*.5 + .71 + offset +
      .17*Math.sin(8*r+arm) + .045*Math.sin(30*r+arm) + gaussian()*(lane<.6 ? .18 : .065);
    const edge = Math.min(1, Math.max(0,(1.13-r)*3.8));
    const heat = rand() + 1.03*r;
    const color = heat<.39 ? amber : heat<.84 ? gold : heat<1.18 ? pearly : ice;
    const power = (.40+.87*rand()) * edge * (1.15-.23*r) *
      (arm%2 ? .42 : 1)*(lane<.6 ? 1 : .68)*(.85+.20*Math.cos(24*r+arm));
    const warp = Math.sin(angle*2+r*7)*.047*r;
    const x = Math.cos(angle)*r, y = Math.sin(angle)*r;
    star(x,y,warp+gaussian()*.012,color,power*.031,19+rand()*52);
    for (let k=0; k<11; k++) {
      const w = (k<6 ? .011 : .066) * (.70+r*.54);
      const bright = rand()**7;
      star(x+gaussian()*w,y+gaussian()*w,warp+gaussian()*w*.43,color,
        power*(.157+bright), .78+1.92*bright);
    }
  }
  // Central bulge and loose stellar halo.
  for (let i=0; i<bulge; i++) {
    const r = rand()**1.31;
    const a = rand()*Math.PI*2;
    const color = r<.13 ? pearly : rand()<.68 ? gold : amber;
    star(Math.cos(a)*r*1.14,Math.sin(a)*r,gaussian()*(.035+r*.093),color,
      i<1800 ? .014 : .092+rand()**4*.84, i<1800 ? 18+rand()*78 : .96+rand()*1.32);
  }
  for (let i=0; i<halo; i++) {
    const r=rand()**1.2;
    star(gaussian()*.30*r,gaussian()*.23*r,gaussian()*.065*r,rand()<.6?pearly:gold,
          i<380 ? .009 : .18+rand()*.4,i<380 ? 38+rand()*64 : .76+rand());
  }
  gl.uniform1i(u.field, cursor/7);
  for (let i=0; i<background; i++) {
    const r = rand()**6;
    const x=gaussian()*1.9, y=gaussian()*1.9, z=gaussian()*1.16;
    const color=rand()<.26 ? pearly : ice;
    star(x,y,z,color,.26+.81*r,1.46+2.8*r);
    if(r>.63) star(x,y,z,color,.095,9+rand()*7);
  }

  const buffer = gl.createBuffer();
  gl.bindBuffer(gl.ARRAY_BUFFER,buffer);
  gl.bufferData(gl.ARRAY_BUFFER,vertices.subarray(0,cursor),gl.STATIC_DRAW);
  const count=cursor/7;
  for (const [name,n,offset] of [['position',3,0],['light',4,12]]) {
    const loc = gl.getAttribLocation(program,name);
    gl.enableVertexAttribArray(loc);
    gl.vertexAttribPointer(loc,n,gl.FLOAT,false,28,offset);
  }
  gl.enable(gl.BLEND);
  let previous=null, lightMode=null;
  return (v, day) => {
    const pixel = devicePixelRatio;
    const w = Math.round(v.width*pixel), h = Math.round(v.height*pixel);
    // Hover, search, chapter changes and card placement only affect the foreground.
    if (surface.width===w && surface.height===h && previous && day===lightMode &&
        previous.time===v.time && previous.size===v.size && previous.x===v.x && previous.y===v.y &&
        previous.tx===v.tx && previous.ty===v.ty &&
        previous.rotation.every((n,i)=>n===v.rotation[i] && previous.background[i]===v.background[i]))return;
    previous=v;
    lightMode=day;
    if (surface.width!==w || surface.height!==h) {
      surface.width=w; surface.height=h;
      gl.viewport(0,0,w,h);
    }
    gl.clearColor(+day,+day,+day,1);
    gl.clear(gl.COLOR_BUFFER_BIT);
    gl.blendFunc(day?gl.ZERO:gl.ONE,day?gl.ONE_MINUS_SRC_COLOR:gl.ONE);
    gl.uniform1f(u.distanceToEye,v.distance);
    gl.uniformMatrix3fv(u.background,false,v.background);
    gl.uniformMatrix3fv(u.camera,false,v.rotation);
    gl.uniform2f(u.screen,2*v.size/v.width,-2*v.size/v.height);
    gl.uniform2f(u.travel,2*v.tx/v.width,-2*v.ty/v.height);
    gl.uniform2f(u.center,2*v.x/v.width-1,1-2*v.y/v.height);
    gl.uniform1i(u.day,+day);
    gl.uniform1f(u.pixel,pixel*Math.min(1.2,Math.max(.77,v.size/v.zoom/570)));
    gl.uniform1f(u.zoom,v.zoom);
    gl.uniform1f(u.time,v.time*.0016);
    gl.drawArrays(gl.POINTS,0,count);
  };
}
