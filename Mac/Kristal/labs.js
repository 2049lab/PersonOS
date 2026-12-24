"use strict";
// Use the same deterministic teaching models as the QPP course. No market or account inputs.
function setupLab(kind,area,render) {
  const inputs = document.createElement("div")
  const result = document.createElement("div")
  inputs.className = "inputs"
  result.className = "output"
  area.before(inputs,result)
  const format = value => value.toLocaleString("zh-CN",{maximumFractionDigits:2})
  function field(label,node) {
    const holder = document.createElement("label")
    holder.append(label,node)
    inputs.append(holder)
    return node
  }
  function number(label,value,min,max,step=1) {
    const control=document.createElement("input")
    Object.assign(control,{type:"number",value,min,max,step})
    field(label,control)
    return ()=> Math.max(min,Math.min(max,Number.isFinite(control.valueAsNumber)?control.valueAsNumber:value))
  }
  function select(label, list, current) {
    const control=document.createElement("select")
    for (const item of list) control.add(new Option(item.label,item.id))
    control.value=current
    return field(label,control)
  }
  function plot(series, xLabel, yLabel, extra={}) {
    render({
      legend:{type:"scroll",top:0,itemWidth:14,itemHeight:8},
      tooltip:{trigger:"axis",renderMode:"richText",confine:true},
      grid:{left:4,right:28,top:64,bottom:36,containLabel:true},
      xAxis:{type:"value",name:xLabel,nameLocation:"middle",nameGap:28},
      yAxis:{type:"value",name:yLabel,scale:true,nameTextStyle:{align:"left"}},
      series:series.map(([name,data])=>({type:"line",showSymbol:false,name,data})),...extra
    })
  }
  let update
  if (kind === "compounding-wealth") {
    const model=window.compoundingWealth
    const principal=number("本金（元）",100000,0,1e10,10000)
    const contribution=number("每次定投（元）",5000,0,1e8,1000)
    const years=number("年数",20,1,100)
    const rate=number("年化收益率（%）",12,-90,100,0.5)
    const volatility=number("年化扰动（%）",20,0,200)
    const freq=select("定投频率",[{id:"day",label:"每天"},{id:"week",label:"每周"},{id:"month",label:"每月"}],"month")
    const target=select("参考目标",model.WEALTH_LINES,"round20")
    let seed=20260813
    const change=document.createElement("button")
    change.textContent="更换路径"
    change.onclick=()=>{seed++;update()}
    inputs.append(change)
    update=()=>{
      const r=model.simulateCompounding({principal:principal(),contribution:contribution(),years:years(),
        freq:freq.value,annualRate:rate()/100,annualVol:volatility()/100,seed})
      const points=model.downsamplePoints(r.points)
      const threshold=model.resolveWealthLine(target.value).yuan
      const hit=model.firstCrossing(r.points,threshold)
      const line=key=>points.map(p=>[+p.year.toFixed(3),+(p[key]/10000).toFixed(2)])
      result.textContent="累计投入 "+model.formatYuan(r.investedEnd)+" 元　模拟终值 "+model.formatYuan(r.noisyEnd)+" 元　"+
        (hit==null?"未达到参考目标":"首次达到目标 "+format(hit)+" 年")
      plot([["累计投入",line("invested")],["固定增长",line("deterministic")],["扰动路径",line("noisy")],
            ["目标",[[0,threshold/10000],[years(),threshold/10000]]]],"年","万元")
    }
  } else {
    const model=window.optionLab
    const expiry=kind==="option-strategy-payoffs"
    if (!expiry && kind!=="option-price-sensitivities") throw Error("Unsupported model")
    const presets=expiry?model.OPTION_PRESETS:model.TERM_PRESETS
    const preset=select("组合",presets,expiry?"butterfly":"straddle")
    const spot=number(expiry?"到期价格":"当前价格",100,1,10000)
    const days=expiry?null:number("已过天数",0,0,30)
    const near=expiry?null:number("近月 IV（%）",60,1,300)
    const far=expiry?null:number("远月 IV（%）",60,1,300)
    let position, read
    function prepare() {
      position=model.presetPosition(model.resolveOptionPreset(presets,preset.value))
      if (!expiry) return
      while (inputs.children.length>2) inputs.lastChild.remove()
      const underlying=number("标的数量",position.underlying,-100,100)
      const legs=position.legs.map((leg,index)=>{
        const label=(index+1)+(leg.kind==="call"?" 看涨":" 看跌")
        const quantity=number(label+"数量",leg.quantity,-100,100)
        const strike=number("执行价",leg.strike,1,10000)
        const premium=number("权利金",+leg.premium.toFixed(2),0,10000,0.1)
        return ()=>({...leg,quantity:quantity(),strike:strike(),premium:premium()})
      })
      read=()=>({...position,underlying:underlying(),legs:legs.map(fn=>fn())})
    }
    prepare()
    preset.oninput=prepare
    update=()=>{
      const p=expiry?read():position
      const value=(s,price)=>expiry?model.expiryPnl(s,price):model.modelPnl(s,price,days(),near()/100,far()/100)
      const grid=model.priceGrid(p)
      const series=[["组合损益",grid.map(x=>[x,+value(p,x).toFixed(3)])]]
      if (expiry) {
        p.legs.forEach((leg,index)=>series.push([(index+1)+(leg.kind==="call"?" 看涨":" 看跌"),
          grid.map(x=>[x,+value({...p,underlying:0,legs:[leg]},x).toFixed(3)])]))
      } else {
        series.push(["开仓时",grid.map(x=>[x,+model.modelPnl(p,x,0,0.6).toFixed(3)])])
      }
      result.textContent="价格 "+format(spot())+" 时，组合损益 "+format(value(p,spot()))+"　净权利金 "+format(model.netPremium(p))
      if (!expiry) {
        const g=model.positionGreeks(p,spot(),days(),near()/100,far()/100)
        if (g) result.textContent+="　"+Object.entries(g).map(([k,v])=>k+" "+format(v)).join("　")
      }
      plot(series,"标的价格","损益")
    }
  }
  inputs.oninput=update
  update()
}
