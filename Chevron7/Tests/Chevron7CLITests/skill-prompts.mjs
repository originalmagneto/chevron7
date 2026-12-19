// Verify discovery metadata, independently of any host model or credentials.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";

const prompts = {
  qes: ["Podpíš mi túto zmluvu.", "Kto podpísal túto zmluvu?", "Je tento podpis kvalifikovaný?", "Sign this PDF", "Verify signature"],
  qts: ["Má to časovú pečiatku?", "Over časovú pečiatku.", "Check timestamp"],
  pdfa: ["Prekonvertuj to do PDF/A.", "Je toto PDF vhodné na archiváciu?", "Check PDF/A compliance"],
  dokument: ["Vyber dokument.", "Zruš žiadosť.", "Preveď do PDF/A a podpíš.", "Convert then sign"],
};
const normalize = s => s.toLowerCase().replace(/[.?]$/u, "");
const metadata = Object.keys(prompts).map(name => {
  const file = new URL("../../../plugins/chevron7/skills/" + name + "/SKILL.md", import.meta.url);
  const description = readFileSync(file, "utf8").match(/^description: (.+)$/m)[1];
  return [name, normalize(description)];
});
for (const [skill, examples] of Object.entries(prompts)) {
  for (const prompt of examples) {
    assert.deepEqual(metadata.filter(([, text]) => text.includes(normalize(prompt))).map(([name]) => name), [skill], prompt);
  }
}
console.log("15 unbranded Slovak and English prompt examples covered by discovery metadata");
