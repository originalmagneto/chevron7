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
  append(child) { this.children.push(child); }
  replaceChildren() {
    this.children.forEach(c => c.isConnected = false);
    this.children = [];
  }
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
    querySelector: tag => tag === "template" ? {content:{cloneNode:()=>new Element("svg")}} : elements[tag] ??= new Element(tag),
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
