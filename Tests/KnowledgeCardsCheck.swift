import AppKit
import WebKit

/// Check an offline 'cards' response in the same WebKit reader as the app.
@main enum KnowledgeCardsCheck {
    struct Cards: Decodable { let cardJSON: String; let count: Int }
    @MainActor static func main() async throws {
        let args = CommandLine.arguments
        let root = URL(fileURLWithPath: args[1], isDirectory: true)
        let input = try Data(contentsOf: URL(fileURLWithPath: args[2]))
        let response = try JSONDecoder().decode(Cards.self, from: input)
        NSApplication.shared.setActivationPolicy(.accessory)
        let width = Double(ProcessInfo.processInfo.environment["READER_QA_WIDTH"] ?? "") ?? 930
        let box = NSRect(x: -9000, y: -9000, width: width, height: 780)
        let window = NSWindow(contentRect: box, styleMask: .borderless, backing: .buffered, defer: false)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: box, configuration: config)
        window.contentView = view
        view.appearance = NSAppearance(named: .darkAqua)
        window.orderBack(nil)
        view.loadFileURL(root.appendingPathComponent("cards.html"), allowingReadAccessTo: root)
        for _ in 0..<200 {
            if !view.isLoading, try await view.evaluateJavaScript("typeof showKnowledge") as? String == "function" { break }
            try await Task.sleep(for: .milliseconds(50))
        }
        let check = """
        const cards=JSON.parse(json).map(c=>({...c,...c.view})), $=s=>document.querySelector(s), count=s=>document.querySelectorAll(s).length
        const target=cards.find(c=>c.chart && c.term && c.content.startsWith(c.term) && c.content.includes('$$'))||cards.at(-1)
        window.showKnowledge(json,target.id)
        await document.fonts.ready
        const md=knowledgeMarkdown()
        const prices=md.render('仅售 $X 你会买吗，还是 $20？')
        if(prices.includes('katex') || !prices.includes('$20')) throw Error('prices treated as math')
        if(!md.render('比例 $a/b$').includes('katex')) throw Error('inline formula lost')
        for(const host of ['local','qpp','unknown']){
          const url='personos-source://'+host+'/notes/one%20two.md'
          if(md.render('[Note]('+url+')').includes('href=')!==(host!=='unknown'))throw Error('source link '+host)
        }
        if ($('article h1').textContent!==target.title||$('#list,#catalog,#rail,#guide')) throw Error('initial page')
        if ($('#sky').hidden || !$('#sheet') || $('#sheet').hidden) throw Error('expected an in-place card')
        if ($('#approve,#edit,#panel,#meter,#state,#drafts,#export') || /通过并继续|待审|导出审阅/.test(document.body.innerText)) throw Error('review workflow')
        const article=$('article')
        if (target.chart && target.term?.match(/^(.+?)（(.+)）$/) && target.content.startsWith(target.term) &&
            $('.equation') && article.scrollHeight>article.clientHeight+$('.equation').offsetTop) {
          for(const a of $('#sheet').getAnimations())a.finish()
          const line=$('.equation')
          const offset=()=>line.getBoundingClientRect().top-article.getBoundingClientRect().top
          article.scrollTop+=offset()-46
          const before=offset()
          $('#expand').click()
          if (Math.abs(offset()-before)>3)throw Error('lost formula on expand '+before+' -> '+offset())
          $('#expand').click()
          if (Math.abs(offset()-before)>3)throw Error('lost formula on collapse '+before+' -> '+offset())
          if (!$('#jump option')||!$('.en')||$('.lead').textContent.startsWith(target.term))throw Error('reading hierarchy')
          $('#jump').selectedIndex=1
          $('#jump').dispatchEvent(new Event('change'))
          if (Math.abs($('.frame').offsetTop-article.scrollTop-14)>2)throw Error('jump to figure')
          $('#jump').selectedIndex=0
          $('#jump').dispatchEvent(new Event('change'))
          if(article.scrollTop>1)throw Error('return to heading')
        }
        const totals={cards:0,math:0,figures:0,plots:0,variants:0,implementations:0}
        const find=$('#finder input')
        for (const c of cards){
          $('#backSky').click()
          find.value=c.title
          find.dispatchEvent(new Event('input'))
          const hit=[...document.querySelectorAll('#suggestions [role=option]')].find(row=>row.dataset.id===c.id)
          if (!hit) throw Error('card missing from search '+c.id)
          hit.click()
          if ($('#sheet').hidden || $('#sky').hidden || !$('#stars').isConnected) throw Error('card replaced sky')
          const article=$('article')
          if (!article.querySelector('h1')||article.querySelector('h1').textContent!==c.title) throw Error(c.id+' title')
          if (article.querySelector('.katex-error')) throw Error(c.id+' math '+article.querySelector('.katex-error').title)
          if (c.view && count('article .formula .equation')<c.content.split('$$').length/2-0.5) throw Error(c.id+' missing formula')
          if (article.querySelector('script,iframe,object,embed')) throw Error(c.id+' executable markup')
          for(const image of article.querySelectorAll('img.card-figure')){
            await image.decode()
            if(!image.naturalWidth || !image.naturalHeight) throw Error(c.id+' missing image')
          }
          if (c.chart&&!article.querySelector('.market svg')) throw Error(c.id+' chart')
          if (c.grid&&!article.querySelector('.market table')) throw Error(c.id+' grid')
          for(const v of [...(c.variants||[]),...(c.implementations||[])]) {
            if(!article.textContent.includes(v.title||v.name)) throw Error(c.id+' missing extension')
          }
          if (document.documentElement.scrollWidth>innerWidth+1 || article.scrollWidth>article.clientWidth+1) throw Error(c.id+' width')
          totals.cards++
          totals.figures+=count('article figure')
          totals.plots+=count('article figure svg')
          totals.math+=count('article .formula .equation')
          totals.variants+=(c.variants||[]).length
          totals.implementations+=(c.implementations||[]).length
          if(totals.cards%20===0) await new Promise(r=>setTimeout(r,0))
        }
        await document.fonts.ready
        $('#backSky').click()
        if ($('#sky').hidden || knowledgeGraph(cards).nodes.length!==size) throw Error('return to sky')
        if(getComputedStyle($('#stars')).outlineStyle!=='none')throw Error('canvas focus outline')
        const sample=knowledgeGraph([{id:'a',related:['b','a','missing']},{id:'b',related:['a']}])
        if (sample.edges.length!==1 || sample.hubs.length!==1) throw Error('invalid relations')
        const mode=$('#mode')
        if(mode.value!=='auto'||document.body.classList.contains('day'))throw Error('system dark appearance')
        for(const value of ['light','dark','auto']){
          mode.value=value
          mode.dispatchEvent(new Event('change'))
          if(document.body.classList.contains('day')!==(value==='light'))throw Error(value+' appearance')
        }
        find.value=target.title
        find.dispatchEvent(new Event('input'))
        $('#suggestions [role=option]').click()
        if ($('#sky').hidden || $('#sheet').hidden || $('article h1').textContent!==target.title) throw Error('sky search')
        $('#expand').click()
        if (!$('#sheet').classList.contains('expanded')) throw Error('expanded card')
        $('#backSky').click()
        if (!$('#sheet').hidden || $('#sky').hidden) throw Error('close card')
        return JSON.stringify(totals)
        """
        do {
            let result: Any = try await withCheckedThrowingContinuation { cont in
                view.callAsyncJavaScript(check, arguments: ["json": response.cardJSON, "size": response.count],
                                         in: nil, in: .page) { cont.resume(with: $0) }
            }
            view.appearance = NSAppearance(named: .aqua)
            for _ in 0..<50 {
                if try await view.evaluateJavaScript("document.body.classList.contains('day')") as? Bool == true { break }
                try await Task.sleep(for: .milliseconds(20))
            }
            guard try await view.evaluateJavaScript("document.body.classList.contains('day')") as? Bool == true else {
                print("FAIL system appearance change")
                exit(1)
            }
            print("WebKit", width, result)
            if args.count > 3 {
                let image = try await view.takeSnapshot(configuration: nil)
                if let tiff = image.tiffRepresentation {
                    try NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:])?
                        .write(to: URL(fileURLWithPath: args[3]))
                }
            }
        } catch {
            let info = (error as NSError).userInfo
            print("FAIL", info["WKJavaScriptExceptionMessage"] ?? info, info["WKJavaScriptExceptionLineNumber"] ?? "")
            exit(1)
        }
    }
}
