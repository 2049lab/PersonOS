"use strict";
// Use deterministic teaching models. No market or account inputs.
// This bundled reader can run without a native coordinator. Match the first
// supported preference and leave document content and preset names alone.
const readerLocale = (globalThis.navigator?.languages ?? []).find(
  tag => /^(zh|en)(-|$)/i.test(tag)
) ?? "en"
const readerChinese = /^zh(-|$)/i.test(readerLocale)
function readerText(chinese, english) { return readerChinese ? chinese : english }

function setupLab(kind,area,render) {
  const inputs = document.createElement("div")
  const result = document.createElement("div")
  inputs.className = "inputs"
  result.className = "output"
  area.before(inputs,result)
  const format = value => value.toLocaleString(readerLocale,{maximumFractionDigits:2})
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
    const principal=number(readerText("本金（元）","Principal (CNY)"),100000,0,1e10,10000)
    const contribution=number(readerText("每次定投（元）","Contribution (CNY)"),5000,0,1e8,1000)
    const years=number(readerText("年数","Years"),20,1,100)
    const rate=number(readerText("年化收益率（%）","Annual return (%)"),12,-90,100,0.5)
    const volatility=number(readerText("年化扰动（%）","Annual volatility (%)"),20,0,200)
    const freq=select(readerText("定投频率","Frequency"),[{id:"day",label:readerText("每天","Daily")},{id:"week",label:readerText("每周","Weekly")},{id:"month",label:readerText("每月","Monthly")}],"month")
    const target=select(readerText("参考目标","Target"),model.WEALTH_LINES,"round20")
    let seed=20260813
    const change=document.createElement("button")
    change.textContent=readerText("更换路径","New path")
    change.onclick=()=>{seed++;update()}
    inputs.append(change)
    update=()=>{
      const r=model.simulateCompounding({principal:principal(),contribution:contribution(),years:years(),
        freq:freq.value,annualRate:rate()/100,annualVol:volatility()/100,seed})
      const points=model.downsamplePoints(r.points)
      const threshold=model.resolveWealthLine(target.value).yuan
      const hit=model.firstCrossing(r.points,threshold)
      const line=key=>points.map(p=>[+p.year.toFixed(3),+(p[key]/10000).toFixed(2)])
      result.textContent=readerChinese ? "累计投入 "+model.formatYuan(r.investedEnd)+" 元　模拟终值 "+model.formatYuan(r.noisyEnd)+" 元　"+
        (hit==null?"未达到参考目标":"首次达到目标 "+format(hit)+" 年") :
        `Invested CNY ${format(r.investedEnd)} · Simulated value CNY ${format(r.noisyEnd)} · ` +
        (hit==null?"Target not reached":`Target reached after ${format(hit)} years`)
      plot([[readerText("累计投入","Total invested"),line("invested")],[readerText("固定增长","Steady growth"),line("deterministic")],[readerText("扰动路径","Simulated path"),line("noisy")],
            [readerText("目标","Target"),[[0,threshold/10000],[years(),threshold/10000]]]],readerText("年","Years"),readerText("万元","CNY 10,000"))
    }
  } else {
    const model=window.optionLab
    const expiry=kind==="option-strategy-payoffs"
    if (!expiry && kind!=="option-price-sensitivities") throw Error("Unsupported model")
    const presets=expiry?model.OPTION_PRESETS:model.TERM_PRESETS
    const preset=select(readerText("组合","Strategy"),presets,expiry?"butterfly":"straddle")
    const spot=number(expiry?readerText("到期价格","Price at expiry"):readerText("当前价格","Current price"),100,1,10000)
    const days=expiry?null:number(readerText("已过天数","Days elapsed"),0,0,30)
    const near=expiry?null:number(readerText("近月 IV（%）","Near-term IV (%)"),60,1,300)
    const far=expiry?null:number(readerText("远月 IV（%）","Longer-term IV (%)"),60,1,300)
    let position, read
    function prepare() {
      position=model.presetPosition(model.resolveOptionPreset(presets,preset.value))
      if (!expiry) return
      while (inputs.children.length>2) inputs.lastChild.remove()
      const underlying=number(readerText("标的数量","Underlying quantity"),position.underlying,-100,100)
      const legs=position.legs.map((leg,index)=>{
        const label=(index+1)+(leg.kind==="call"?readerText(" 看涨"," call"):readerText(" 看跌"," put"))
        const quantity=number(label+readerText("数量"," quantity"),leg.quantity,-100,100)
        const strike=number(readerText("执行价","Strike price"),leg.strike,1,10000)
        const premium=number(readerText("权利金","Premium"),+leg.premium.toFixed(2),0,10000,0.1)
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
      const series=[[readerText("组合损益","Strategy P&L"),grid.map(x=>[x,+value(p,x).toFixed(3)])]]
      if (expiry) {
        p.legs.forEach((leg,index)=>series.push([(index+1)+(leg.kind==="call"?readerText(" 看涨"," call"):readerText(" 看跌"," put")),
          grid.map(x=>[x,+value({...p,underlying:0,legs:[leg]},x).toFixed(3)])]))
      } else {
        series.push([readerText("开仓时","At entry"),grid.map(x=>[x,+model.modelPnl(p,x,0,0.6).toFixed(3)])])
      }
      result.textContent=readerChinese ? "价格 "+format(spot())+" 时，组合损益 "+format(value(p,spot()))+"　净权利金 "+format(model.netPremium(p)) :
        `Price ${format(spot())} · Strategy P&L ${format(value(p,spot()))} · Net premium ${format(model.netPremium(p))}`
      if (!expiry) {
        const g=model.positionGreeks(p,spot(),days(),near()/100,far()/100)
        if (g) result.textContent+="　"+Object.entries(g).map(([k,v])=>k+" "+format(v)).join("　")
      }
      plot(series,readerText("标的价格","Underlying price"),readerText("损益","P&L"))
    }
  }
  inputs.oninput=update
  update()
}
