// Only package known local math modules at build time. A course import is data-only.
import { createHash } from "node:crypto"
import { lstatSync, readFileSync, writeFileSync } from "node:fs"
import * as nodeModule from "node:module"
import { resolve } from "node:path"

function modelDirectory() {
  if (process.env.PERSONOS_DISTRIBUTION === "1") return
  const directory = process.env.PERSONOS_COURSE_MODELS
  const project = process.env.PERSONOS_QPP_SOURCE // Older builds supplied the project root.
  if (!directory && !project) return
  let base = resolve(directory || project)
  for (const name of directory ? [""] : ["", "frontend", "src", "features", "knowledge"]) {
    base = resolve(base, name)
    if (!lstatSync(base, { throwIfNoEntry: false })?.isDirectory()) return
  }
  return base
}

const source = modelDirectory()
const modules = {
  optionLab: "e430044b854e116f495f9347ab30183667a3edf11c698293301d59dd520e7bbe",
  compoundingWealth: "b066552d0559f07f94107f3125d26c209c89cc3eca162715ca2528597f7862c4"
}
const model = []
for (const [name, hash] of Object.entries(source ? modules : {})) {
  const path = resolve(source, name + ".ts")
  const code = lstatSync(path, { throwIfNoEntry: false })?.isFile() ? readFileSync(path, "utf8") : ""
  if (!nodeModule.stripTypeScriptTypes || createHash("sha256").update(code).digest("hex") !== hash) {
    console.warn("Skipping optional course model " + name + ". Use Node 22.13+ and matching course sources.")
    continue
  }
  const script = nodeModule.stripTypeScriptTypes(code)
  const names = [...script.matchAll(/^export\s+(?:const|function)\s+(\w+)/gm)].map(m => m[1])
  model.push("window." + name + " = (() => {\n" + script.replace(/^export\s+/gm, "") + "\nreturn {" + names.join(",") + "}\n})();")
}
writeFileSync(resolve(process.argv[2], "models.js"), model.join("\n"))
