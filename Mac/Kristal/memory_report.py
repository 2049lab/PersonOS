"""A private, offline review of the native results. Never embed full conversations."""

import json
import os
import sqlite3
from contextlib import closing
from datetime import datetime

from memory_conclusions import LABELS

TEMPLATE = """<!doctype html><html lang="zh-Hans"><head>
<meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1">
<meta http-equiv="Content-Security-Policy" content="default-src 'none'; style-src 'unsafe-inline'; script-src 'unsafe-inline'; form-action 'none'; base-uri 'none'">
<title>TiMem · 记忆核对</title>
<style>
*{box-sizing:border-box}body{background:#f6f7f6;color:#202b2c;margin:0;font:15px/1.68 -apple-system,BlinkMacSystemFont,system-ui,sans-serif}
main{max-width:1020px;margin:auto;padding:40px 5vw 100px}header,nav,footer,.row{display:flex;gap:10px;align-items:center;flex-wrap:wrap}header{justify-content:space-between;color:#536368}
header strong{font-size:18px;letter-spacing:-.5px;color:#172a2e}header i{display:inline-block;font:normal 600 18px ui-monospace;padding:4px 6px;background:#17474c;color:white;border-radius:4px}
h1{margin:32px 0 4px;font-size:32px;letter-spacing:-1.2px}small,footer,aside,.meta{color:#59696f;font-size:13px}
nav{position:sticky;top:0;z-index:1;padding:16px 0;background:#f6f7f6}
button,select,input{color:inherit;font:inherit;padding:8px 12px;border:1px solid #d1dada;border-radius:8px;background:white;min-width:0;max-width:100%}
input[type=search]{flex:1;min-width:160px}button,select,summary{cursor:pointer}
button:disabled{color:#909999;cursor:default}button:not(:disabled):hover,summary:hover{color:#137275}
article{background:white;border:1px solid #e1e6e6;border-radius:12px;padding:18px 22px;margin:12px 0;overflow-wrap:anywhere}
h2{font-size:18px;letter-spacing:-.2px;line-height:1.45;margin:6px 0}p{margin:5px 0}
.tag{background:#e6f1ee;color:#175950;padding:1px 8px;border-radius:5px;font-weight:500}
blockquote{margin:8px 0;border-left:3px solid #b7d5ce;padding-left:14px;color:#48585c;white-space:pre-wrap}
details{margin-top:10px}summary{font-size:14px;color:#275d62}footer{justify-content:center;margin-top:23px}
section{margin:12px 0 0 3px;padding:4px 0 4px 14px;border-left:1px solid #d6dfde}
.prominent{font-weight:550;color:#14494e;background:#f3f8f7;border-radius:6px;padding:8px 12px;margin-top:10px}
.meta{font-family:ui-monospace,monospace}aside{margin-top:18px}
</style></head><body><main>
<header><strong><i>Ti</i> TiMem</strong>本机私有 · 离线核对</header>
<h1 id="heading">记忆核对</h1><div id="stats"></div>
<nav><select id="level" aria-label="层级"></select><select id="stream" aria-label="来源"></select><input type="date" id="day" aria-label="本地日期"><input type="search" id="q" placeholder="查找事项、进度或原句"></nav>
<small id="counter"></small><div id="list"></div>
<footer><button id="prev">上一页</button><span id="page"></span><button id="next">下一页</button></footer>
<aside>时间采用生成报告时的本机时区，跨日段按最后一条证据的时间归入当日。日回顾仅汇总互动和手记。资料不代表亲历，图片和视频只处理已有文字。引文可用于核对，不能保证模型的每个判断都准确。请勿外发此文件。</aside>
<script type="application/json" id="data">__DATA__</script>
<script>
const $=id=>document.getElementById(id), all=JSON.parse($("data").textContent), rows=all.rows;
const labels={current:"当前决定",unresolved:"待核对",history:"决定历史",action:"行动",decision:"决定",intent:"意向",discussion:"讨论",reference:"资料",unknown:"证据不足",day:"日回顾",session:"会话摘要",segment:"记忆段"};
const tag=(p,t,v,c)=>{let el=document.createElement(t);if(v!=null) el.textContent=v;if(c) el.className=c;p.appendChild(el);return el};
const option=(id,value,title)=>{tag($(id),"option",title).value=value};
const details=(p,label)=>{let d=tag(p,"details");tag(d,"summary",label);return d};
$("heading").textContent=all.preview?"AI 会话 · 记忆核对":"从当天进展回到原句";
$("stats").textContent=all.counts;
if(rows.some(x=>x.events?.length))for(const k of ["current","unresolved","history"])option("level",k,labels[k]);
for(const k of ["session","day","segment"]) if(rows.some(x=>x.l===k)) option("level",k,labels[k]);
option("stream","","全部来源"); for(const s of [...new Set(rows.filter(x=>x.l==="segment").map(x=>x.s))].sort())option("stream",s,s);
let page=0, matched=[], size=18;
const parts=new Map(rows.filter(x=>x.l==="segment").map(x=>[x.id,x]));
const events=new Map();
for(const row of parts.values())for(const e of row.events||[])events.set(e.id,{row,e});
const decisions=Array.from(events.values(),({row,e})=>({
 l:"history",s:row.s,at:e.at||row.at,id:row.id,
 t:e.binding?[e.binding.scope,e.binding.object].join(" · "):e.label,
 m:row.e[e.ref],a:e.label,events:[e],
 bucket:e.current?"current":["conflict","insufficient"].includes(e.status)?"unresolved":"history"
})).sort((a,b)=>b.at.localeCompare(a.at));
function historyOf(box,entry){
 const d=details(box,"查看决定经过及原句");
 d.ontoggle=()=>{
  if(!d.open||d.children.length>1)return;
  let first=entry;
  const seen=new Set();
  while(events.has(first.previous)&&!seen.has(first.id)){seen.add(first.id);first=events.get(first.previous).e}
  seen.clear();
  for(let step=events.get(first.id);step&&!seen.has(step.e.id);step=events.get(step.e.next)){
   const {row,e}=step;
   seen.add(e.id);
   tag(d,"div",(e.at||row.at)+" · "+row.s+" · "+e.label+(e.id===entry.id?" · 本段":""),"meta");
   tag(d,"blockquote",row.e[e.ref]);tag(d,"small",[row.source,row.id,e.span.join("–")].filter(Boolean).join(" · "),"meta");
  }
 };
}
function draw(p,x,child=false){
 let box=tag(p,child?"section":"article"), r=tag(box,"div",null,"row meta");
 tag(r,"span",x.at); tag(r,"span",x.s);tag(r,"span",labels[x.k]||labels[x.l],"tag");
 tag(box,"h2",x.t); tag(box,"p",x.a);tag(box,"p",x.m,"prominent");
 if(x.o)tag(box,"p","未决 · "+x.o);
 if(x.refs){let d=details(box,"查看 "+x.refs.length+" 段依据");d.ontoggle=()=>{if(d.open&&d.children.length===1)for(const id of x.refs){let v=parts.get(id);if(v)draw(d,v,true)}}}
 if(x.events)for(const e of x.events)historyOf(box,e);
 if(x.e){let d=details(box,"核对原句"); for(const a of x.e){tag(d,"blockquote",a)}tag(d,"small",x.id,"meta")}
}
function render(){
 const list=$("list");list.replaceChildren();for(const x of matched.slice(page*size,(page+1)*size))draw(list,x);
 $("counter").textContent="共 "+matched.length+" 条";$("page").textContent=(page+1)+" / "+Math.max(1,Math.ceil(matched.length/size));
 $("prev").disabled=page===0;$("next").disabled=(page+1)*size>=matched.length; if(!matched.length)tag(list,"article","没有符合条件的记忆。")
}
function filter(){
 const q=$("q").value.trim().toLowerCase(),s=$("stream").value,d=$("day").value,l=$("level").value;
 const reviewing=["current","unresolved","history"].includes(l);
 const bySource=reviewing||l==="segment";
 $("stream").disabled=!bySource;page=0;
 matched=(reviewing?decisions:rows).filter(x=>(x.l===l||x.bucket===l)&&(!s||!bySource||s===x.s)&&(!d||x.at.startsWith(d))&&(!q||[x.t,x.m,x.a,x.o,...(x.e||[])].join(" ").toLowerCase().includes(q)));render();
}
for(const id of ["stream","day","q","level"])$(id).oninput=filter;
$("prev").onclick=()=>{page--;render();scrollTo(0,0)};$("next").onclick=()=>{page++;render();scrollTo(0,0)};filter()
</script></main></body></html>"""


def report(path):
    file = path.with_suffix(".html")
    rows = []
    with closing(sqlite3.connect(path.as_uri() + "?mode=ro", uri=True)) as db:
        stats = json.loads(db.execute("select metadata from timem_build").fetchone()[0])
        sources = dict(
            db.execute("""select l.segment_id, case when s.subtype='agent.session' then 'AI 会话'
        else json_extract(i.metadata,'$.library') end from kristal_segment_sources l
        join kristal_items i using(item_id) join kristal_segments s using(segment_id)""")
        )
        originals = dict(
            db.execute("""select l.segment_id,coalesce(json_extract(i.metadata,'$.original'),i.item_id)
            from kristal_segment_sources l join kristal_items i using(item_id)""")
        )
        names = {
            "image": "图片文字",
            "video": "视频帧文字",
            "knowledge": "知识卡",
            "course": "课程",
            "PersonOS": "手记",
        }
        for level, stamp, data in db.execute(
            "select level,end_ms,data from kristal_memories order by end_ms desc,memory_id"
        ):
            record = json.loads(data)
            a = record["interpretation"]
            ids = record["hits"][0]["segments"]
            t = datetime.fromtimestamp(stamp / 1000)
            r = {
                "l": level,
                "at": t.strftime("%Y-%m-%d" if level == "day" else "%Y-%m-%d %H:%M"),
                "t": a["title"],
                "a": a["summary"],
                "m": a["memory"],
                "o": a["open"],
                "k": a.get("kind"),
            }
            if level == "segment":
                lib = sources[ids[0]]
                r.update(id=ids[0], s=names.get(lib, lib))
                evidence = a.get("evidence") or [{"quote": a["quote"]}]
                if "resolution" in a:
                    r["source"] = originals.get(ids[0])
                    r["events"] = [
                        dict(
                            event,
                            span=evidence[event["ref"]]["span"],
                            at=datetime.fromtimestamp(
                                event["at_us"] / 1_000_000
                            ).strftime("%Y-%m-%d %H:%M")
                            if "at_us" in event
                            else r["at"],
                            label=LABELS[event["state"]] + "（历史）"
                            if event["status"] == "superseded"
                            else LABELS[event["status"]],
                        )
                        for event in a["resolution"]["events"]
                    ]
                r["e"] = [
                    {"user": "用户 · ", "assistant": "助手 · "}.get(e.get("role"), "")
                    + e["quote"]
                    for e in evidence
                ]
            else:
                r.update(s="AI 会话" if level == "session" else "当日互动", refs=ids)
            rows.append(r)
    counts = "  ·  ".join(
        f"{n:,} {unit}"
        for n, unit in [
            (stats["segments"], "段记忆"),
            (stats["views"].get("session"), "个会话摘要"),
            (stats["views"].get("day"), "份日回顾"),
        ]
        if n
    )
    body = json.dumps(
        {"preview": stats["preview"], "rows": rows, "counts": counts},
        ensure_ascii=False,
        separators=(",", ":"),
    ).replace("<", "\\u003c")
    temp = file.with_suffix(".tmp")
    temp.write_text(TEMPLATE.replace("__DATA__", body))
    os.chmod(temp, 0o600)
    temp.replace(file)
