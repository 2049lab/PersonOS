// Only package known local math modules at build time. A course import is data-only.
import { createHash } from "node:crypto"
import { existsSync, readFileSync, writeFileSync } from "node:fs"
import * as nodeModule from "node:module"
import { resolve } from "node:path"

const source = process.env.PERSONOS_QPP_SOURCE
const modules = {
  optionLab: "e430044b854e116f495f9347ab30183667a3edf11c698293301d59dd520e7bbe",
  compoundingWealth: "b066552d0559f07f94107f3125d26c209c89cc3eca162715ca2528597f7862c4"
}
const model = []
for (const [name, hash] of Object.entries(source ? modules : {})) {
  const path = resolve(source, "frontend/src/features/knowledge", name + ".ts")
  const code = existsSync(path) ? readFileSync(path, "utf8") : ""
  if (!nodeModule.stripTypeScriptTypes || createHash("sha256").update(code).digest("hex") !== hash) {
    console.warn("Skipping optional QPP model " + name + ". Use Node 22.13+ and the matching QPP sources.")
    continue
  }
  const script = nodeModule.stripTypeScriptTypes(code)
  const names = [...script.matchAll(/^export\s+(?:const|function)\s+(\w+)/gm)].map(m => m[1])
  model.push("window." + name + " = (() => {\n" + script.replace(/^export\s+/gm, "") + "\nreturn {" + names.join(",") + "}\n})();")
}
writeFileSync(resolve(process.argv[2], "models.js"), model.join("\n"))
