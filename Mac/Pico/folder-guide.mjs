// Local, read-only playbooks. A folder cannot install skills or grant tools.
export const skills = {
  lesson: {
    name: '课程与案例',
    guide: '抽读目录和一课的结论。提取学员要解决的问题、可迁移做法、边界。把案例中的主角换掉后判断是否仍成立。人名、朝代和演示产品只作出处。',
  },
  reuse: {
    name: '复用已有整理',
    guide: '对照目录、卡片字段、引文和版本，识别已整理成果。按来源或版本复用，以 reuse 保留条目。原稿仅作 reference。不能判断新旧时保留差异，不重写卡片。',
  },
  project: {
    name: '项目与决策',
    guide: '核对项目背景、参与方和时间。分清提议、批准、执行、撤回。结论附依据和待定项，最近编辑时间不能证明项目状态。团队目标不得归为个人目标。',
  },
  research: {
    name: '研究与路线',
    guide: '先找综述、章节、对比和路线图，再用一手资料核查。分别标明问题、证据、候选技术和待验证假设。引用某项研究不能证明已采用。',
  },
  authorship: {
    name: '作者与个人线索',
    guide: '核对谁在什么时候说了什么。引述、角色扮演、示例、收藏、团队口径不能证明个人经历。偏好需明确表达，画像只留自述线索，变化需有前后对照。作者身份待本人确认。',
  },
}

export const facets = {
  knowledge: '知识', event: '经历', project: '项目', goal: '目标', person: '人物', idea: '想法', cognition: '认知',
  change: '观点变化', decision: '决策', preference: '偏好', profile: '画像',
}
const personal = new Set(['event', 'goal', 'cognition', 'preference', 'profile', 'change', 'person'])
const cues = {
  knowledge: /定义|方法|原理|教程|课程|适用|局限|definition|principle|lesson/i,
  event: /我(?:参加了|完成了|经历了|搬到|去了)|I (?:visited|finished|joined)\b/i,
  project: /项目|里程碑|交付|进度|排期|负责人|roadmap|milestone/i,
  goal: /我的目标|我希望|我计划|我打算|my goal|I plan\b/i,
  person: /与.{1,12}(?:合作|沟通|讨论)|我和.{1,12}(?:一起|开会)|I met\b/i,
  cognition: /我认为|我的判断|我不认同|我意识到|我原来以为|我发现|I believe/i,
  idea: /我认为|我觉得|我的想法|观点|设想|假设|I think\b/i,
  change: /以前.{1,60}现在|起初.{1,60}后来|不再|used to\b/i,
  decision: /决定|决议|结论|已确定|已通过|作废|撤回|decided|approved/i,
  preference: /我(?:更)?(?:喜欢|偏好|倾向|习惯|不喜欢)|我通常|I prefer\b/i,
  profile: /我是|我负责|我的工作|我的职业|I (?:am|work)\b/i,
}
export function signals(file) {
  const source = file.title + '\n' + file.text
  return Object.keys(cues).filter(key => cues[key].test(source))
}

// One passage may support multiple views. First-person text is never proof of the owner's identity.
export function classify({ voice, views, quote }, selected) {
  if (!['material', 'team', 'author'].includes(voice) || !Array.isArray(views) || !views.length ||
      views.length > 5 || views.some(v => !Object.hasOwn(facets, v))) throw Error('请核对主体和记忆类型。')
  if (views.some(v => personal.has(v))) {
    if (voice !== 'author' || !selected.includes('authorship') || !/我(?!们)|本人|\b(?:I|my)\b/i.test(quote))
      throw Error('个人线索需要 authorship 和明确的第一人称自述。团队、转述和案例不归给个人。')
    if (views.includes('change') && !cues.change.test(quote))
      throw Error('变化需要前后对照。')
  }
  if (voice === 'material' && views.some(v => !['knowledge', 'idea'].includes(v)))
    throw Error('教材、论文和引用只可作为知识或观点，不代表参与或采纳。')
  return { voice, views: [...new Set(views)] }
}

// Coverage is a sampling hint only. Do not turn cue matches into statements about people.
export function inventory(files, previous) {
  const seen = new Map(), copies = new Map(), representatives = new Map()
  const changes = new Set(), known = previous?.manifest
  for (const file of files) {
    if (known && known[file.pathID] !== file.digest) changes.add(file.id)
    if (file.digest && seen.has(file.digest)) {
      copies.set(file.id, seen.get(file.digest))
      continue
    }
    seen.set(file.digest, file.id)
    const tags = signals(file)
    for (const tag of tags) {
      const item = representatives.get(tag) ?? { count: 0, example: file.id }
      item.count++
      if (changes.has(file.id)) item.example = file.id
      representatives.set(tag, item)
    }
  }
  const distinct = files.filter(f => !copies.has(f.id))
  return { distinct, copies, changes, candidates: Object.fromEntries(representatives) }
}

// Sparse model output becomes an explicit review for each view. Missing evidence is not a negative fact.
export function triage(findings) {
  return Object.entries(facets).map(([key, name]) => {
    const matching = findings.filter(f => f.views.includes(key))
    const state = !matching.length ? 'unknown' : matching.every(f => f.voice === 'author') ? 'unconfirmed' : 'candidate'
    return { key, name, state }
  })
}
