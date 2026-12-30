"use strict";
const panel = document.querySelector("dialog")
document.documentElement.lang = readerLocale
panel.setAttribute("aria-label", readerText("放大图表","Enlarged chart"))
panel.querySelector("button").textContent = readerText("关闭","Close")
const article = document.querySelector("article")
const charts = new Map()
const palette = ["#4266ae","#179881","#bd6a35","#8165bc","#c0526e","#557c8e","#998034","#4396bb"]
const labelStyle = {fontFamily:'-apple-system, "PingFang SC", sans-serif', color:"#555967"}
const elements = value => value == null ? [] : Array.isArray(value) ? value : [value]
const resize = new ResizeObserver(entries => {
  for (const entry of entries) {
    const chart = charts.get(entry.target)
    if (chart && entry.contentRect.width > 0) chart.resize({silent:true})
  }
})

function el(tag, text) {
  const node = document.createElement(tag)
  if (text != null) node.textContent = text
  return node
}

function unmount(node) {
  resize.unobserve(node)
  charts.get(node)?.dispose()
  charts.delete(node)
}

function mount(node, option) {
  const chart = echarts.init(node, null, {renderer:"canvas", locale:"ZH"})
  charts.set(node, chart)
  chart.setOption(option)
  resize.observe(node)
  return chart
}

function simple(f) {
  const scatter = f.kind === "scatter"
  const multiple = f.series.length > 1
  return {
    grid:{left:6, right:24, containLabel:true, top:(multiple ? 44 : 12) + (f.y_label ? 22 : 0),bottom:f.x_label ? 32 : 8},
    legend:multiple ? {top:0, left:0, type:"scroll", itemWidth:15, itemHeight:8} : undefined,
    tooltip:{trigger:scatter ? "item" : "axis"},
    xAxis:{type:scatter ? "value" : "category", data:scatter ? undefined : f.x.map(String),
      name:f.x_label, nameLocation:"middle", nameGap:30, axisLabel:{hideOverlap:true, fontSize:11}},
    yAxis:{type:f.log_y ? "log" : "value", name:f.y_label, nameGap:10, nameTextStyle:{align:"left",fontSize:11}},
    series:f.series.map(item=>({type:f.kind,name:item.name,data:item.data,
      symbol:!scatter && f.x.length>40 ? "none" : "circle",symbolSize:scatter?6:5,
      barMaxWidth:28,lineStyle:{width:2},connectNulls:false}))
  }
}

// Only declarative local options are accepted. Render tooltip text on canvas.
function parseFigures(json) {
  return JSON.parse(json, (key,value)=>{
    if (["__proto__","constructor","prototype","graphic","extraCssText","link","sublink","backgroundImage"].includes(key)) {
      if (key !== "link" || !Array.isArray(value)) return undefined
    }
    if (typeof value === "string" && /^\s*(?:image:\/\/|(?:https?|file|javascript|data):)/i.test(value)) return ""
    if (key === "tooltip" && value && typeof value === "object") {
      for (const opts of elements(value)) Object.assign(opts,{renderMode:"richText",confine:true})
    }
    return value
  })
}

// Graph coordinates in the course use different horizontal and vertical units.
// Fit the node positions to the display rectangle so symbols and arrows stay round.
function fitGraph(series, width, height) {
  const {data,links} = series
  const pairs = links.flatMap(edge=>[edge.source,edge.target])
  if (pairs.length === data.length && new Set(pairs).size === data.length &&
      data.every(d=>pairs.includes(d.name))) {
    // Disjoint transfers read as rows. The arrow goes from payer to recipient.
    const inset = Math.round(width*0.37)
    Object.assign(series,{left:inset,right:inset,top:60,bottom:30,symbolSize:10,draggable:true})
    Object.assign(series.lineStyle,{curveness:0,width:1.6,color:"source"})
    series.label={show:true,distance:12,fontSize:13,lineHeight:19,width:inset-19,overflow:"breakAll",color:"#343946"}
    for (const item of data) {
      const i = pairs.indexOf(item.name)
      item.x = (i%2)*(width-2*inset)
      item.y = Math.floor(i/2)*(height-90)/(links.length-1)
      item.label = {position:i%2 ? "right" : "left"}
    }
    return
  }
  const xs=data.map(item=>item.x),ys=data.map(item=>item.y)
  const cell=Math.min(132, Math.max(56,Math.floor(width/new Set(xs).size)-8))
  series.left = series.right = Math.ceil(cell/2)+5
  series.label = {...series.label,fontSize:11,lineHeight:16,width:cell,overflow:"breakAll",color:"#343946"}
  if (!series.height) {
    series.top=68
    series.bottom=70
  }
  const dy = typeof series.height==="string" ? height*parseFloat(series.height)/100 : height-series.top-series.bottom
  for (const item of data) {
    item.x=(item.x-Math.min(...xs))*(width-2*series.left)/Math.max(1,Math.max(...xs)-Math.min(...xs))
    item.y=(item.y-Math.min(...ys))*dy/Math.max(1,Math.max(...ys)-Math.min(...ys))
  }
}

function styleChart(o, width, height) {
  o.animation = false
  o.textStyle = {...labelStyle,...o.textStyle}
  o.color ??= palette
  for (const axis of elements(o.yAxis)) {
    axis.splitLine = {lineStyle:{color:"#eceef3"}, ...axis.splitLine}
    axis.axisLabel = {hideOverlap:true, ...axis.axisLabel}
  }
  for (const legend of elements(o.legend)) {
    legend.type = "scroll"
    legend.textStyle = {fontSize:11,...labelStyle,...legend.textStyle}
  }
  for (const series of o.series) {
    if (series.type === "graph") fitGraph(series,width,height)
  }
  return o
}

const enlarged = panel.querySelector(".full")
function closeFull() {
  unmount(enlarged)
  if (panel.open) panel.close()
}
panel.querySelector("button").onclick = closeFull
panel.addEventListener("cancel", closeFull)

function draw(node, f) {
  const header = el("header")
  const enlarge = el("button",readerText("放大","Enlarge"))
  enlarge.setAttribute("aria-label",readerText("放大图表 ","Enlarge chart · ") + f.title)
  header.append(el("strong",f.title),enlarge)
  const area = el("div")
  area.className = "chart"
  area.style.height = Math.min(900,Math.max(300,Number(f.height)||330)) + "px"
  area.setAttribute("role","img")
  area.setAttribute("aria-label",f.title)
  const note = el("figcaption")
  const label = f.status === "real_data_ready" ? readerText("历史数据","Historical data") : readerText("教学示意","Illustration")
  const caption = (f.caption || "").replace(/^(教学示意|口径)[：:]\s*/,"")
  if (caption.length>130) {
    const details = el("details")
    details.append(el("summary",label + readerText(" · 查看来源与口径"," · Sources and methods")),document.createTextNode(caption))
    note.append(details)
  } else note.append(el("span",label),document.createTextNode(caption))
  node.replaceChildren(header,area,note)
  const update = option=>{
    const config = styleChart(structuredClone(option),area.clientWidth,area.clientHeight)
    const chart = charts.get(area)
    if (chart) chart.setOption(config,true)
    else mount(area,config)
    enlarge.onclick = ()=>{
      panel.querySelector("strong").textContent = f.title
      panel.showModal()
      mount(enlarged,styleChart(structuredClone(option),enlarged.clientWidth,enlarged.clientHeight))
    }
  }
  if (f.kind === "lab") window.setupLab(f.option.lab,area,update)
  else update(f.kind === "echarts" ? f.option : simple(f))
}

function setReadingSize(size) {
  document.documentElement.style.fontSize = size + "px"
}

function showPage(title, markup, text, json, size) {
  closeFull()
  for (const node of charts.keys()) unmount(node)
  setReadingSize(size)
  document.querySelector("h1").textContent = title
  article.className = markup ? "" : "plain"
  if (markup) {
    article.innerHTML = markup
    const figures = new Map(parseFigures(json).map(f=>[f.id,f]))
    for (const table of article.querySelectorAll("table")) {
      const wrapper = el("div")
      wrapper.className="table-scroll"
      table.replaceWith(wrapper)
      wrapper.append(table)
    }
    renderMathInElement(article,{throwOnError:false,trust:false,maxExpand:1000})
    for (const node of article.querySelectorAll("figure")) {
      const id = node.textContent.trim().match(/^figure:([\w-]+)$/)?.[1]
      if (!id) continue
      const figure = figures.get(id)
      if (!figure) {
        node.textContent = readerText("请从课程来源更新数据，再查看这张图。","Refresh the course data to see this chart.")
        continue
      }
      try {
        draw(node,figure)
      } catch (err) {
        const area = node.querySelector(".chart")
        if (area) unmount(area)
        node.dataset.failed = id
        node.textContent = figure.title + readerText(" · 暂时无法绘制，请检查图表数据和本机组件。"," · Can’t draw this chart. Check the source data and local components.")
        console.warn(id,err.message)
      }
    }
  } else article.textContent = text
  window.scrollTo(0,0)
}
