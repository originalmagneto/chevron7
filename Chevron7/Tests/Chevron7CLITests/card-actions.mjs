// Run against the HTML returned by resources/read. No live tools or documents.
import assert from "node:assert/strict";
import { readFileSync } from "node:fs";
import { runInNewContext } from "node:vm";
import { randomUUID } from "node:crypto";

const html = readFileSync(0, "utf8");
const script = html.match(/<script>([\s\S]*?)<\/script>/)[1];
const file = "/test/Zmluva.pdf";
const pdf = { input: { name: "Zmluva.pdf" }, matches2b: false, canRewrite: true, signed: false };

class Element {
  constructor(tag) { this.tag = tag; this.children = []; this.isConnected = true; }
  classList = {
    contains: key => (this.className || "").split(" ").includes(key),
    toggle: (key,on) => {
      const names = new Set((this.className || "").split(" ").filter(Boolean));
      if(on) names.add(key); else names.delete(key);
      this.className = [...names].join(" ");
    },
  };
  append(child) { this.children.push(child); }
  replaceChildren() {
    this.children.forEach(c => c.isConnected = false);
    this.children = [];
  }
  querySelector(tag) { return this.children.find(el => el.tag === tag); }
  querySelectorAll() { return this.children; }
  setAttribute() {}
}

function host({ writable = true, supported = true, result = pdf, path = file } = {}) {
  const elements = {};
  const sent = [];
  let receive, timeout;
  const parent = { postMessage: m => sent.push(m) };
  const document = {
    addEventListener() {},
    createElement: tag => elements[tag] = new Element(tag),
    querySelector: tag => ["template","#seal","#pen","#paper","#alert","#waiting"].includes(tag) ? {content:{cloneNode:()=>new Element("svg")}} : elements[tag] ??= new Element(tag),
  };
  runInNewContext(script, {
    document, parent, crypto: { randomUUID },
    addEventListener: (_, fn) => receive = fn,
    ResizeObserver: class { observe() {} },
    setTimeout: fn => timeout = fn, clearTimeout: () => {},
  });
  const send = (data, source = parent) => receive({ source, data: { jsonrpc: "2.0", ...data } });
  const wrap = result => ({ structuredContent: { ok: true, result }, _meta: { "chevron7/writable": writable } });
  send({ id: 1, result: { hostCapabilities: supported ? {serverTools: {}} : {} } });
  send({ method: "ui/notifications/tool-input", params: {arguments: {file: path}} });
  send({ method: "ui/notifications/tool-result", params: wrap(result) });
  const buttons = () => elements.nav.children.filter(el => el.tag === "button");
  const click = label => buttons().find(b => b.textContent === label).onclick();
  const calls = () => sent.filter(m => m.method === "tools/call");
  const answer = result => send({id: calls().at(-1).id, result: wrap(result)});
  assert.equal(calls().length, 0);
  return { buttons, click, calls, answer, send, expire: () => timeout(), elements };
}

for (const options of [{writable:false},{supported:false},{path:"/test/Other.pdf"}])
  assert.equal(host(options).buttons().length, 0);
const protectedPDF = host({result:{...pdf, signed:true, canRewrite:false}});
assert.ok(!protectedPDF.buttons().some(b => b.textContent.includes("Konvertovať")));
protectedPDF.click("Overiť podpisy");
assert.equal(protectedPDF.calls()[0].params.name, "chevron7_validate");

const card = host();
card.click("Konvertovať");
const copy = card.calls()[0].params.arguments.output;
assert.equal(copy, "/test/Zmluva-PDFA.pdf");
card.answer({matches2b:true,output:{path:copy},signed:false});
card.click("");
assert.equal(card.calls().length, 1);
const [format,level] = card.elements.nav.children;
format.children[0].value = "asice";
level.children[0].value = "B";
card.click("Podpísať");
card.click("Podpísať");
assert.equal(card.calls().length, 2);
const sign = card.calls()[1];
assert.equal(sign.params.name, "chevron7_sign");
assert.equal(sign.params.arguments.file, copy);
assert.equal(sign.params.arguments.output, "/test/Zmluva-PDFA-podpisane.asice");
assert.ok(sign.params.arguments.requestKey);
card.send({id:sign.id,error:{}}, {});
card.send({id:99,error:{}});
card.answer({jobId:"one",state:"awaitingConfirmation"});
card.expire();
assert.equal(card.calls()[2].params.arguments.jobId, "one");
card.answer({jobId:"one",state:"awaitingConfirmation"});
card.click("Zrušiť žiadosť");
assert.equal(card.calls()[3].params.name, "chevron7_job_cancel");
card.answer({jobId:"one",state:"cancelled"});
assert.equal(card.buttons().length, 0);

const unknown = host();

unknown.click("Podpísať");
assert.equal(unknown.calls()[0].params.arguments.format, "pades");
assert.equal(unknown.calls()[0].params.arguments.level, "T");
unknown.expire();
unknown.answer({jobId:"late",state:"awaitingConfirmation"});
assert.equal(unknown.buttons().length, 0);
assert.equal(unknown.calls().length, 1);
console.log("Card actions, permissions, busy state, cancellation and timeout passed");


const sig = { signerDisplayName:"Test", state:"valid", format:"PAdES_BASELINE_T",
  signingTime:"2026-12-19T16:08:42Z", hasTimestamp:true,
  signatureTimestamp:{authority:"Example",time:"2026-12-19T16:08:43Z"} };
const report = {input:pdf.input, validationPerformed:true, validationState:"valid",
  signatureCount:1, unverifiedDocumentCount:0, tree:{signatures:[sig]}};
const proof = host({result:report});
assert.equal(proof.elements.article.className,"proof good");
proof.elements["#detail"].onclick();
assert.ok(proof.elements.article.classList.contains("expanded"));
proof.elements["#more"].onclick();
assert.ok(proof.elements.article.classList.contains("menu"));
assert.equal(proof.calls().length,0);
for (const patch of [{validationPerformed:false},{validationError:"failed"},{signatureCount:2},
  {unverifiedDocumentCount:1},{validationState:"indeterminate"}]) {
  assert.equal(host({result:{...report,...patch}}).elements.article.className,"proof");
}
const mixed = host({result:{...report,signatureCount:2,validationState:"invalid",
  tree:{signatures:[sig],documents:[{name:"inner",nested:{signatures:[{...sig,state:"invalid"}]}}]}}});
assert.equal(mixed.elements.article.className,"proof bad");
assert.ok(!mixed.buttons().some(b => b.textContent.includes("podpis")));
const delivered = host({result:{state:"completed",result:{signed:true,verification:report}}});
assert.equal(delivered.elements.article.className,"proof good");
assert.equal(delivered.buttons().length,0);
console.log("Signature summary, partial validation, nested signatures and delivery passed");

for (const [result,tone] of [
  [pdf,""], [{...pdf,matches2b:true},"good"],
  [{validationState:"unsigned",signatureCount:0},"muted"],
  [{state:"signing",jobId:"x"},"info"],
  [{state:"failed"},"bad"], [{state:"cancelled"},"muted"],
  [{state:"outcomeUnknown"},""],
]) {
  const view=host({result});
  assert.equal(view.elements.article.className.trim(),("proof flow "+tone).trim());
  assert.equal(view.calls().length,0);
}
console.log("Shared PDF/A, signing and job status cards passed");
