"""Exercise a locally generated report offline. Test results never include user terms."""
from __future__ import annotations

import sys
from pathlib import Path

from playwright.sync_api import sync_playwright


def visit(page, full):
    return page.evaluate("""(full) => {
        const click = el => el.click(), controls = s => Array.from(document.querySelectorAll(s))
        const select = (el, k) => {
            el.value = k
            el.dispatchEvent(new Event('change', {bubbles:true}))
        }
        let pages=0, plots=0, reviews=0, imScopes=0
        const abnormal = new Set()
        const check = () => {
            if(document.documentElement.scrollWidth > innerWidth+1) abnormal.add('overflow')
            const body = document.querySelector('#body')
            if(!body.innerText.trim()) abnormal.add('empty')
            if(/\\b(NaN|undefined|Infinity)\\b/.test(body.innerText)) abnormal.add('value')
            if(document.querySelector('[style*="NaN"]')) abnormal.add('geometry')
            pages++
        }
        const byId = id => document.getElementById(id)
        const switchTo = (id, value) => {
            const el = byId(id)
            if (el) select(el, value)
            if (!el || byId(id)?.value !== value) abnormal.add(id+'-change')
            check()
        }
        const automatic = x => ['自动词串','英文整词'].includes(x.kind)
        const sameWords = (actual, expected) => {
            const seen = new Set(actual)
            return actual.length === expected.length && seen.size === actual.length &&
                   expected.every(x => seen.has(x.word))
        }
        const checkScreens = () => {
            const initial = byId('screen').value
            const modes = controls('#screen option:enabled').map(o => o.value)
            const reviewed = Boolean(r.review?.checked)
            if (reviewed ? initial !== 'review' : !['raw','conservative'].includes(initial))
                abnormal.add('screen-default')
            // Derive the expected set from the report, independently of the UI filters.
            const words = Object.values(r.words).filter(automatic)
            const expected = words.filter(x => !x.review || x.review.label === '保留')
            const displayed = () => controls('#word-choice option[value]').map(o => o.value)
            const checkCandidates = (rows, issue) => {
                const values = displayed().filter(w => r.words[w] && automatic(r.words[w]))
                if (!sameWords(values, rows)) abnormal.add(issue)
            }
            checkCandidates(expected, 'screen-default-words')
            const counts = {}
            for (const mode of ['raw','auto','conservative','lexical','review']) {
                if (!modes.includes(mode)) continue
                switchTo('screen', mode)
                // The empty-list placeholder has no explicit value.
                counts[mode] = displayed().length
                if (mode === 'raw') checkCandidates(words, 'screen-raw-words')
                if (mode === 'review') checkCandidates(expected, 'screen-review-words')
            }
            if (!modes.includes('raw') || (reviewed && !modes.includes('review'))) abnormal.add('screen-modes')
            if (Object.values(counts).some(n => n > counts.raw)) abnormal.add('screen-count')
            switchTo('screen', initial)
        }
        const openWord = id => {
            const button = document.querySelector('#'+id+' [data-word]')
            if (!button) return false
            click(button)
            const dialog = document.querySelector('dialog[open]')
            if (!dialog || byId('term')?.textContent !== button.dataset.word) abnormal.add(id+'-dialog')
            if (id === 'compare-list' && !byId('detail')?.innerText.includes('自动筛选'))
                abnormal.add('compare-detail')
            dialog?.close()
            return true
        }
        const checkCompare = () => {
            const options = controls('#compare-select option:enabled')
            const all = options.find(o => o.label.includes('全部'))
            const background = options.find(o => o.label.includes('背景候选'))
            if (!all?.selected || !background) abnormal.add('compare-options')
            if (!openWord('compare-list')) abnormal.add('compare-word')
            if (byId('compare-find')) {
                for (const query of ['0-no-results-0', '']) {
                    const input = byId('compare-find')
                    input.value = query
                    input.dispatchEvent(new Event('input', {bubbles:true}))
                    if (Boolean(document.querySelector('#compare-list [data-word]')) === Boolean(query))
                        abnormal.add('compare-search')
                    check()
                }
            }
            if (background && all) {
                switchTo('compare-select', background.value)
                switchTo('compare-select', all.value)
            }
        }
        const checkReview = () => {
            reviews++
            const labels = ['保留','忽略']
            const checked = Object.values(r.words).filter(x => x.review)
            const options = controls('#review-select option')
            const initial = byId('review-select').value
            const list = () => controls('#review-list [data-word]').map(b => b.dataset.word)
            if (checked.length !== r.review?.checked || !sameWords(list(), checked))
                abnormal.add('review-count')
            if (checked.some(x => !labels.includes(x.review.label)) ||
                Object.keys(r.review?.counts || {}).some(k => !labels.includes(k)) ||
                options.some(o => o.label.includes('待定') || o.value.includes('待定')) ||
                controls('#body .stats span, #body th').some(el => el.textContent.includes('待定')))
                abnormal.add('review-labels')
            if (D.review_policy) {
                const ignored = checked.filter(x => x.review.label === '忽略')
                const details = controls('#ignore-groups details')
                for (const block of details) block.open = true
                const presented = controls('#ignore-groups [data-word]').map(b=>b.dataset.word)
                if (!sameWords(presented, ignored)) abnormal.add('ignored-coverage')
                for (const block of details) {
                    const title=block.querySelector('strong')?.innerText||''
                    for (const btn of block.querySelectorAll('[data-word]')) {
                        if (!title.includes(r.words[btn.dataset.word].review.reason)) abnormal.add('ignored-reason')
                    }
                    block.open = false
                }
                const prompt = document.querySelector('.prompt-details')
                if (!prompt || prompt.querySelector('pre')?.textContent !== D.review_policy.system)
                    abnormal.add('visible-prompt')
                if (prompt) {prompt.open=true;check();prompt.open=false}
            }
            if (!openWord('review-list')) abnormal.add('review-word')
            for (const label of labels) {
                const option = options.find(o => o.value === label || o.label.trim().startsWith(label))
                const rows = checked.filter(x => x.review.label === label)
                if (!option) { abnormal.add('review-options'); continue }
                switchTo('review-select', option.value)
                if (!sameWords(list(), rows) || rows.length !== (r.review?.counts?.[label] ?? 0))
                    abnormal.add('review-filter')
            }
            switchTo('review-select', initial)
            if (!sameWords(list(), checked)) abnormal.add('review-reset')
        }
        // Include all existing IM populations, even if the navigation accidentally omits one.
        const im = Object.values(D.samples).filter(x => x.kind === 'im')
        if (im.length > 1 && D.im_all) im.push(D.im_all)
        const missingIM = new Set(im.flatMap(x => [x, ...Object.values(x.filters || {})]))
        const all=controls('[data-channel]:not([hidden])').map(b=>b.dataset.channel)
        for (const name of all) {
            click(document.querySelector('[data-channel="'+name+'"]'))
            const source=document.getElementById('stream')
            const options=controls('#stream option')
            for (const opt of full?options:options.slice(0,1)){
                select(source,opt.value)
                const kinds = controls('#chat-type button').map(b=>b.dataset.type)
                const population = scopes[+opt.value][1]
                for (const kind of full&&kinds.length?kinds:['']) {
                    if (kinds.length) click(controls('#chat-type button').find(b => b.dataset.type === kind))
                    const target = kind ? population.filters?.[kind] : population
                    if (r !== target) abnormal.add('scope-change')
                    if (full && name === 'im' && missingIM.delete(r)) imScopes++
                    let openedReview=false, openedMap=false
                    const count=controls('nav button').length
                    for (let i=0;i<count;i++) {
                        const tab = controls('nav button')[i]
                        click(tab)
                        check()
                        if (full && byId('screen')) {
                            openedMap = tab.textContent.trim() === '词语分布'
                            checkScreens()
                        }
                        if (full && byId('compare-select')) checkCompare()
                        if (full && byId('review-select')) {
                            openedReview = tab.textContent.trim() === '模型复核'
                            checkReview()
                        }
                        if(document.getElementById('word-map')){
                            plots++
                            if(!full)continue
                            const choice = document.getElementById('word-choice')
                            if(choice.options.length>1)select(choice,choice.options[1].value)
                            if(document.getElementById('word-info').querySelector('[data-word]')){
                                click(document.querySelector('#word-info [data-word]'))
                                if(!document.querySelector('dialog').open)abnormal.add('dialog')
                                document.querySelector('dialog').close()
                            }
                            const order=document.getElementById('order')
                            for (const o of order.options)select(order,o.value)
                            const input=document.querySelector('#word-search')
                            input.value='0-no-results-0'
                            input.dispatchEvent(new Event('input',{bubbles:true}))
                            if(document.querySelectorAll('#word-map circle').length)abnormal.add('search')
                            click(document.getElementById('reset-map'))
                            const slider=document.getElementById('coverage')
                            slider.value=slider.max
                            slider.dispatchEvent(new Event('input',{bubbles:true}))
                            click(document.getElementById('reset-map'))
                            const plot=document.querySelector('#word-map g[data-focus]')
                            if(plot)plot.dispatchEvent(new MouseEvent('click',{bubbles:true}))
                            check()
                        }
                        for (const id of ['doc-key','gap-kind','local-sort','import-key']){
                            const el=document.getElementById(id)
                            if(el&&el.options.length>1){select(el,el.options[1].value);check()}
                        }
                    }
                    if (full && target?.review?.checked && !openedReview) abnormal.add('review-page')
                    if (full && Object.values(target?.words || {}).some(automatic) && !openedMap)
                        abnormal.add('distribution-page')
                }
            }
        }
        if (full && missingIM.size) abnormal.add('im-scope-missing')
        return {pages,plots,reviews,imScopes,issues:[...abnormal]}
    }""", full)


def main(report):
    with sync_playwright() as session:
        browser = session.chromium.launch(headless=True, args=["--disable-gpu"])
        page = browser.new_page(offline=True)
        errors, requests = [], []
        page.on("pageerror", lambda exc: errors.append(type(exc).__name__))
        page.on("request", lambda req: requests.append(1) if not req.url.startswith(("file:", "blob:")) else None)
        page.goto(report.resolve().as_uri())
        for width in (1280, 925, 768, 390, 320):
            page.set_viewport_size(dict(width=width, height=860))
            result = visit(page, width == 1280)
            print(width, result, flush=True)
            assert not result["issues"] and result["pages"]
        browser.close()
        print("Runtime errors", len(errors), "external requests", len(requests))
        assert not errors and not requests


if __name__ == "__main__":
    main(Path(sys.argv[1]))
