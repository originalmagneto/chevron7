// Checks the real shipped `ditec.js` end to end: addObject -> sign -> getter,
// capturing the emitted sign-begin request and the page callback.
//
// node Chevron7/scripts/ditec-harness.mjs (repo root, no dependencies)
// Exit 0 when every scenario passes, 1 with the first failure.
//
// Covers the paths `webbridge-probe` cannot: it builds WebSignRequest in Swift
// and never executes this file, the adapters or the getters.

import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { fileURLToPath } from 'node:url';

const root = path.dirname(path.dirname(path.dirname(fileURLToPath(import.meta.url))));
const ditecPath = path.join(root, 'Chevron7', 'WebExtension', 'dist', 'ditec.js');
const source = fs.readFileSync(ditecPath, 'utf8');

let failures = 0;
function check(name, cond, extra) {
    if (cond) {
        console.log(`ok: ${name}`);
    } else {
        failures += 1;
        console.log(`FAIL: ${name}${extra !== undefined ? ` (${extra})` : ''}`);
    }
}

// One fresh page per scenario: the shim owns window.ditec's transport and
// answers like the extension would, with the result arriving on the 2nd poll.
function newPage() {
    const requests = [];
    let polls = 0;
    const page = { requests };
    const realSetImmediate = setImmediate;
    const realSetTimeout = setTimeout;
    const listeners = new Map();
    const window = {
        addEventListener(type, fn) {
            if (!listeners.has(type)) listeners.set(type, []);
            listeners.get(type).push(fn);
        },
        dispatchEvent(event) {
            const detail = event.detail || {};
            if (event.type === 'chevron7-request') {
                const { id, kind, request } = detail;
                const replyTo = (reply) => {
                    for (const fn of listeners.get('chevron7-response') || []) {
                        fn({ detail: { id, reply } });
                    }
                };
                if (page.intercept?.(kind, request, replyTo)) return true;
                if (kind === 'status') {
                    realSetImmediate(() => replyTo({ ok: true }));
                } else if (kind === 'sign-begin') {
                    requests.push(JSON.parse(request));
                    const jobID = `job-${requests.length}`;
                    realSetImmediate(() => replyTo({ ok: true, jobID }));
                } else if (kind === 'sign-result') {
                    polls += 1;
                    const done = polls >= 2;
                    const reply = done
                        ? { done: true, ok: true, response: JSON.stringify({ content: 'c2lnbmVk', signedBy: 'Test User', issuedBy: 'Test CA' }) }
                        : { done: false, ok: true };
                    realSetImmediate(() => replyTo(reply));
                } else {
                    realSetImmediate(() => replyTo({ ok: false, error: `unknown kind ${kind}` }));
                }
                return true;
            }
            for (const fn of listeners.get(event.type) || []) fn(event);
            return true;
        },
    };
    class CustomEvent {
        constructor(type, opts) {
            this.type = type;
            this.detail = (opts || {}).detail;
        }
    }
    const sandbox = {
        window,
        CustomEvent,
        console,
        btoa: (s) => Buffer.from(String(s), 'binary').toString('base64'),
        atob: (s) => Buffer.from(String(s), 'base64').toString('binary'),
        // Poll/backoff only; clamp so the suite stays fast.
        setTimeout: (fn, ms, ...args) => realSetTimeout(fn, ms >= 6000 ? ms : Math.min(ms || 0, 10), ...args),
        clearTimeout: (...args) => clearTimeout(...args),
    };
    sandbox.globalThis = sandbox;
    vm.createContext(sandbox);
    vm.runInContext(source, sandbox, { filename: 'ditec.js' });
    return Object.assign(page, { window: sandbox.window });
}

function cbPair() {
    let resolve, reject;
    const promise = new Promise((res, rej) => { resolve = res; reject = rej; });
    const timer = setTimeout(() => reject(new Error('callback timeout')), 10000);
    return {
        promise: promise.finally(() => clearTimeout(timer)),
        callback: {
            onSuccess: (v) => resolve({ status: 'success', value: v }),
            onError: (e) => resolve({ status: 'error', code: e?.code, value: String(e && e.message ? e.message : e) }),
        },
    };
}

async function scenario(name, drive) {
    const page = newPage();
    const ditec = page.window.ditec;
    if (!ditec) {
        check(name, false, 'window.ditec missing');
        return null;
    }
    try {
        const out = await drive(ditec, page);
        return out;
    } catch (e) {
        check(name, false, String(e && e.message ? e.message : e));
        return null;
    }
}

const b64 = (s) => Buffer.from(s, 'utf8').toString('base64');
const XML = '<note><to>portal</to></note>';
const XSD = '<xs:schema xmlns:xs="http://www.w3.org/2001/XMLSchema"/>';
const XSLT = '<xsl:stylesheet version="1.0" xmlns:xsl="http://www.w3.org/1999/XSL/Transform"/>';
const NS = 'http://schemas.gov.sk/form/12345678.v1/1.0';

// --- existing branches: must stay byte-identical ---

await scenario('ditec object present', async (ditec) => {
    check('ditec object present', ditec.isChevron7 === true && ditec.isAutogram === true);
});

await scenario('BpXml request', async (ditec, page) => {
    const added = cbPair();
    ditec.dSigXadesBpJs.addXmlObject('Vseobecna_agenda.xdcf', 'desc', 'fmt', XML,
        'form-id', '1.0', b64(XSD), 'xsd-ref', b64(XSLT), 'xslt-ref',
        'HTML', 'SK', 'шки', true, 'urn:xdc', added.callback);
    check('BpXml addXmlObject ok', (await added.promise).status === 'success');
    const signed = cbPair();
    ditec.dSigXadesBpJs.sign('sig-1', ditec.dSigXadesBpJs.SHA256, null, { onSuccess: () => {} });
    ditec.dSigXadesBpJs.getSignatureWithASiCEnvelopeBase64(signed.callback);
    const r = await signed.promise;
    check('BpXml signs', r.status === 'success', JSON.stringify(r));
    const req = page.requests[0] || {};
    check('BpXml filename strips double xdcf', req.filename === 'Vseobecna_agenda.xml', req.filename);
    check('BpXml mime', req.payloadMimeType === 'application/xml;base64', req.payloadMimeType);
    check('BpXml container', req.container === 'ASiC_E', req.container);
    check('BpXml identifier', req.eform && req.eform.identifier === 'form-id/1.0', req.eform && req.eform.identifier);
    check('BpXml schema reference', req.eform?.schemaIdentifier === 'xsd-ref');
    check('BpXml stylesheet reference', req.eform?.transformationIdentifier === 'xslt-ref');
    check('BpXml embed (!includeRefs)', req.eform && req.eform.embedUsedSchemas === false, String(req.eform && req.eform.embedUsedSchemas));
    check('BpXml schema decoded', req.eform && req.eform.schema === XSD, req.eform && req.eform.schema);
    // D.Signer writes these into the form's DataObjectFormat; eŽaloby needs them (the app decides).
    check('BpXml object description', req.eform && req.eform.objectDescription === 'desc', req.eform && req.eform.objectDescription);
    check('BpXml object identifier', req.eform && req.eform.objectIdentifier === 'fmt', req.eform && req.eform.objectIdentifier);
    check('BpXml layout is the app\'s choice', req.eform && !('dsignerLayout' in req.eform), JSON.stringify(req.eform));
});

await scenario('XadesXml request', async (ditec, page) => {
    const added = cbPair();
    ditec.dSigXadesJs.addXmlObject('form1', 'desc', XML, XSD, NS, 'xsd-ref', XSLT, 'xslt-ref', added.callback);
    check('XadesXml addXmlObject ok', (await added.promise).status === 'success');
    const signed = cbPair();
    ditec.dSigXadesJs.sign('sig-2', ditec.dSigXadesJs.SHA256, null, { onSuccess: () => {} });
    ditec.dSigXadesJs.getSignedXmlWithEnvelope(signed.callback);
    check('XadesXml signs', (await signed.promise).status === 'success');
    const req = page.requests[0] || {};
    check('XadesXml mime', req.payloadMimeType === 'application/xml;base64', req.payloadMimeType);
    check('XadesXml level B', req.signatureLevel === 'XAdES_BASELINE_B', req.signatureLevel);
    check('XadesXml identifier', req.eform && req.eform.identifier === NS, req.eform && req.eform.identifier);
    check('XadesXml schema reference', req.eform?.schemaIdentifier === 'xsd-ref');
    check('XadesXml stylesheet reference', req.eform?.transformationIdentifier === 'xslt-ref');
});

await scenario('XadesXml timestamp level', async (ditec, page) => {
    const added = cbPair();
    ditec.dSigXadesJs.addXmlObject('form1', 'desc', XML, XSD, NS, 'xsd-ref', XSLT, 'xslt-ref', added.callback);
    await added.promise;
    const signed = cbPair();
    ditec.dSigXadesJs.sign('sig-3', ditec.dSigXadesJs.SHA256, null, { onSuccess: () => {} });
    ditec.dSigXadesJs.getSignedXmlWithEnvelopeAndTimeStamp(signed.callback);
    check('XadesXml+T signs', (await signed.promise).status === 'success');
    check('XadesXml+T level', (page.requests[0] || {}).signatureLevel === 'XAdES_BASELINE_T', (page.requests[0] || {}).signatureLevel);
});

await scenario('BpPdf request', async (ditec, page) => {
    const added = cbPair();
    ditec.dSigXadesBpJs.addPdfObject('doc.pdf', 'desc', b64('%PDF-1.4 fake'), '', 'fmt', 0, false, added.callback);
    check('BpPdf addPdfObject ok', (await added.promise).status === 'success');
    const signed = cbPair();
    ditec.dSigXadesBpJs.sign('sig-4', ditec.dSigXadesBpJs.SHA256, null, { onSuccess: () => {} });
    ditec.dSigXadesBpJs.getSignatureWithASiCEnvelopeBase64(signed.callback);
    check('BpPdf signs', (await signed.promise).status === 'success');
    const req = page.requests[0] || {};
    check('BpPdf mime', req.payloadMimeType === 'application/pdf;base64', req.payloadMimeType);
    check('BpPdf no eform', req.eform == null, JSON.stringify(req.eform));
});

// The portals pass a ready-made base64 XML Data Container here (third argument
// the form identifier). It is signed as it is, as upstream autogram-extension
// sends it: never wrapped into a second container.
await scenario('Bp2Xml request', async (ditec, page) => {
    const xdc = b64('<XMLDataContainer/>');
    const added = cbPair();
    ditec.dSigXadesBpJs.addXmlObject2('Vseobecna_agenda.xdcf', 'desc', NS, xdc, XSD, XSLT, added.callback);
    check('Bp2Xml addXmlObject2 ok', (await added.promise).status === 'success');
    const signed = cbPair();
    ditec.dSigXadesBpJs.sign('sig-5', ditec.dSigXadesBpJs.SHA256, null, { onSuccess: () => {} });
    ditec.dSigXadesBpJs.getSignatureWithASiCEnvelopeBase64(signed.callback);
    check('Bp2Xml signs', (await signed.promise).status === 'success');
    const req = page.requests[0] || {};
    check('Bp2Xml filename keeps one xdcf', req.filename === 'Vseobecna_agenda.xdcf', req.filename);
    check('Bp2Xml content passthrough', req.content === xdc, req.content);
    check('Bp2Xml mime', req.payloadMimeType === 'application/vnd.gov.sk.xmldatacontainer+xml;base64', req.payloadMimeType);
    check('Bp2Xml container', req.container === 'ASiC_E', req.container);
    check('Bp2Xml no attachments', req.attachments == null, JSON.stringify(req.attachments));
    check('Bp2Xml identifier', req.eform && req.eform.identifier === NS, req.eform && req.eform.identifier);
    check('Bp2Xml schema and transformation raw', req.eform && req.eform.schema === XSD && req.eform.transformation === XSLT,
        JSON.stringify(req.eform));
    check('Bp2Xml embeds (upstream: no includeRefs)', req.eform && req.eform.embedUsedSchemas === true, String(req.eform && req.eform.embedUsedSchemas));
    check('Bp2Xml object description', req.eform && req.eform.objectDescription === 'desc', req.eform && req.eform.objectDescription);
    check('Bp2Xml object identifier', req.eform && req.eform.objectIdentifier === NS, req.eform && req.eform.objectIdentifier);
    check('Bp2Xml container namespace', req.eform && req.eform.containerXmlns === 'http://data.gov.sk/def/container/xmldatacontainer+xml/1.1',
        req.eform && req.eform.containerXmlns);
});

await scenario('Bp2Xml base64 schema', async (ditec, page) => {
    const added = cbPair();
    ditec.dSigXadesBpJs.addXmlObject2('form', 'desc', NS, b64('<XMLDataContainer/>'), b64(XSD), b64(XSLT), added.callback);
    await added.promise;
    const signed = cbPair();
    ditec.dSigXadesBpJs.getSignatureWithASiCEnvelopeBase64(signed.callback);
    await signed.promise;
    const req = page.requests[0] || {};
    check('Bp2Xml filename gets xdcf', req.filename === 'form.xdcf', req.filename);
    check('Bp2Xml base64 schema decoded', req.eform && req.eform.schema === XSD && req.eform.transformation === XSLT, JSON.stringify(req.eform));
});

// schranka chains one add*Object per document into one signature: D.Signer
// returns one ASiC-E whose signature covers every data object.
await scenario('Bp several documents', async (ditec, page) => {
    const pdf = b64('%PDF-1.4 fake');
    const xdc = b64('<XMLDataContainer/>');
    for (const add of [
        (cb) => ditec.dSigXadesBpJs.addTxtObject('poznamka', 'desc', 'Hello world', 'fmt', cb),
        (cb) => ditec.dSigXadesBpJs.addPdfObject('priloha.pdf', 'desc', pdf, '', 'fmt', 0, false, cb),
        (cb) => ditec.dSigXadesBpJs.addXmlObject2('form', 'desc', NS, xdc, XSD, XSLT, cb),
    ]) {
        const added = cbPair();
        add(added.callback);
        check('Bp several: each document is accepted', (await added.promise).status === 'success');
    }
    const signed = cbPair();
    ditec.dSigXadesBpJs.sign('sig-6', ditec.dSigXadesBpJs.SHA256, null, { onSuccess: () => {} });
    ditec.dSigXadesBpJs.getSignatureWithASiCEnvelopeBase64(signed.callback);
    check('Bp several: one signature', (await signed.promise).status === 'success' && page.requests.length === 1, String(page.requests.length));
    const req = page.requests[0] || {};
    check('Bp several: the PDF carries the signature', req.filename === 'priloha.pdf' && req.content === pdf
        && req.payloadMimeType === 'application/pdf;base64', req.filename);
    check('Bp several: an ASiC-E XAdES request', req.container === 'ASiC_E' && req.signatureLevel === 'XAdES_BASELINE_B',
        `${req.container} ${req.signatureLevel}`);
    check('Bp several: no eForm on the request', req.eform == null, JSON.stringify(req.eform));
    const attachments = req.attachments || [];
    check('Bp several: the others in portal order', attachments.length === 2
        && attachments[0].filename === 'poznamka.txt' && attachments[0].payloadMimeType === 'text/plain;base64'
        && Buffer.from(attachments[0].content, 'base64').toString('utf8') === 'Hello world'
        && attachments[1].filename === 'form.xdcf' && attachments[1].content === xdc
        && attachments[1].payloadMimeType === 'application/vnd.gov.sk.xmldatacontainer+xml;base64',
        JSON.stringify(attachments.map((a) => [a.filename, a.payloadMimeType])));
});

for (const [label, adds, text] of [
    ['without a PDF', (d, cb1, cb2) => {
        d.dSigXadesBpJs.addTxtObject('a', 'desc', 'A', 'fmt', cb1);
        d.dSigXadesBpJs.addPngObject('b', 'desc', b64('png'), 'fmt', cb2);
    }, 'PDF'],
    ['with a form built from XML', (d, cb1, cb2) => {
        d.dSigXadesBpJs.addPdfObject('a.pdf', 'desc', b64('%PDF-1.4'), '', 'fmt', 0, false, cb1);
        d.dSigXadesBpJs.addXmlObject('form', 'desc', 'fmt', XML, 'form-id', '1.0', b64(XSD), 'xsd', b64(XSLT), 'xsl',
            'TXT', 'sk', '', false, 'http://data.gov.sk/def/container/xmldatacontainer+xml/1.1', cb2);
    }, 'formulár'],
]) {
    await scenario(`Bp several ${label}`, async (ditec, page) => {
        const first = cbPair();
        const second = cbPair();
        adds(ditec, first.callback, second.callback);
        await first.promise;
        await second.promise;
        const signed = cbPair();
        ditec.dSigXadesBpJs.getSignatureWithASiCEnvelopeBase64(signed.callback);
        const r = await signed.promise;
        check(`Bp several ${label}: refused with a reason`, r.status === 'error' && r.value.includes(text), JSON.stringify(r));
        check(`Bp several ${label}: nothing sent`, page.requests.length === 0, String(page.requests.length));
    });
}

// A XAdES envelope with several documents is a different artifact (one XML
// signature over several references), not an ASiC-E: refused, not substituted.
await scenario('Xades several documents', async (ditec, page) => {
    const first = cbPair();
    const second = cbPair();
    ditec.dSigXadesJs.addPdfObject('a.pdf', 'desc', b64('%PDF-1.4'), '', 'fmt', 0, false, first.callback);
    ditec.dSigXadesJs.addPdfObject('b.pdf', 'desc', b64('%PDF-1.4'), '', 'fmt', 0, false, second.callback);
    await first.promise;
    await second.promise;
    const signed = cbPair();
    ditec.dSigXadesJs.getSignedXmlWithEnvelopeBase64(signed.callback);
    const r = await signed.promise;
    check('Xades several: refused', r.status === 'error' && r.value.includes('XAdES'), JSON.stringify(r));
    check('Xades several: nothing sent', page.requests.length === 0, String(page.requests.length));
});

// A portal that added a document and walked away must not have it signed with
// the next one: initialize starts every portal's signing flow afresh.
await scenario('initialize drops an abandoned document', async (ditec, page) => {
    const stale = cbPair();
    ditec.dSigXadesBpJs.addPdfObject('stary.pdf', 'desc', b64('%PDF-1.4 old'), '', 'fmt', 0, false, stale.callback);
    await stale.promise;
    ditec.dSigXadesBpJs.sign('stale-id', 'digest', 'policy', {});
    const init = cbPair();
    ditec.dSigXadesBpJs.initialize(init.callback);
    check('initialize succeeds', (await init.promise).status === 'success');
    const added = cbPair();
    ditec.dSigXadesBpJs.addPdfObject('novy.pdf', 'desc', b64('%PDF-1.4 new'), '', 'fmt', 0, false, added.callback);
    await added.promise;
    const signed = cbPair();
    ditec.dSigXadesBpJs.getSignatureWithASiCEnvelopeBase64(signed.callback);
    await signed.promise;
    const req = page.requests[0] || {};
    check('initialize: an abandoned signature ID does not follow the new document', req.requestID?.startsWith('ditec-'));
    check('initialize: only the new document is signed', req.filename === 'novy.pdf' && req.attachments == null,
        `${req.filename} ${JSON.stringify(req.attachments)}`);
});

// The previous PFS workflow may still be waiting on the app when the
// portal initializes a new one. Hold the reply until the new PDF is staged.
for (const outcome of ['signed', 'failed']) {
    await scenario(`late identification (${outcome})`, async (ditec, page) => {
        const bp = ditec.dSigXadesBpJs;
        const held = cbPair();
        page.intercept = (kind, request, reply) => {
            if (kind !== 'sign-result' || request !== 'job-1') return false;
            held.callback.onSuccess(reply);
            return true;
        };
        bp.addPdfObject('old.pdf', '', b64('%PDF-old'), '', '', 0, false, {});
        bp.sign('old-id', bp.SHA256, null, {});
        const old = cbPair();
        bp.getSignerIdentification(old.callback);
        const { value: reply } = await held.promise;
        const init = cbPair();
        bp.initialize(init.callback);
        await init.promise;
        bp.addPdfObject('new.pdf', '', b64('%PDF-new'), '', '', 0, false, {});
        const early = cbPair();
        bp.getSignatureWithASiCEnvelopeBase64(early.callback);
        check(`late ${outcome}: no overlapping native request after reset`,
            (await early.promise).code === -200 && page.requests.length === 1);
        reply(outcome === 'signed'
            ? { done: true, ok: true, response: JSON.stringify({ content: b64('old result'), signedBy: 'Old signer' }) }
            : { done: true, ok: false, error: 'Old failure' });
        const cancelled = await old.promise;
        check(`late ${outcome}: superseded callback is cancelled`,
            cancelled.status === 'error' && cancelled.code === bp.ERROR_SIGNING_CANCELLED, JSON.stringify(cancelled));
        const next = cbPair();
        bp.getSignatureWithASiCEnvelopeBase64(next.callback);
        const result = await next.promise;
        check(`late ${outcome}: new getter returns the new result`, result.status === 'success'
            && result.value === b64('signed') && page.requests.length === 2
            && page.requests[1].content === b64('%PDF-new'), JSON.stringify(result));
        check(`late ${outcome}: new getter has a fresh ID without sign()`,
            page.requests[0].requestID === 'old-id' && page.requests[1]?.requestID?.startsWith('ditec-'));
    });
}

await scenario('overlap', async (ditec, page) => {
    const bp = ditec.dSigXadesBpJs;
    bp.addPdfObject('first.pdf', '', b64('%PDF-test'), '', '', 0, false, {});
    bp.sign('id-1', bp.SHA256, null, {});
    const first = cbPair();
    bp.getSignerIdentification(first.callback);
    for (const [label, attempt] of [
        ['identify', (cb) => bp.getSignerIdentification(cb)],
        ['getter', (cb) => bp.getSignatureWithASiCEnvelopeBase64(cb)],
        ['other adapter', (cb) => ditec.dSigXadesJs.getSignedXmlWithEnvelope(cb)],
        ['change ID', (cb) => bp.sign('id-2', bp.SHA256, null, cb)],
        ['add object', (cb) => bp.addPdfObject('extra.pdf', '', b64('%PDF-extra'), '', '', 0, false, cb)],
    ]) {
        const second = cbPair();
        attempt(second.callback);
        check(`overlap: reject ${label}`, (await second.promise).code === -200);
    }
    check('overlap: original identification survives', (await first.promise).value === 'CN=Test User');
    const changed = cbPair();
    bp.sign('replacement', bp.SHA256, null, changed.callback);
    check('overlap: a fresh ID cannot claim the existing signature', (await changed.promise).code === -200);
    const envelope = cbPair();
    bp.getSignatureWithASiCEnvelopeBase64(envelope.callback);
    check('overlap: one signature supplies the name and envelope', (await envelope.promise).value === b64('signed')
        && page.requests.length === 1 && page.requests[0].requestID === 'id-1');
    const repeated = cbPair();
    bp.getSignatureWithASiCEnvelopeBase64(repeated.callback);
    check('overlap: no second delivery or implicit re-sign', (await repeated.promise).code === -200 && page.requests.length === 1);
});

await scenario('concurrent initialize', async (ditec, page) => {
    const bp = ditec.dSigXadesBpJs;
    const old = cbPair();
    const current = cbPair();
    bp.initialize(old.callback);
    bp.initialize(current.callback);
    check('initialize: superseded callback is cancelled', (await old.promise).code === bp.ERROR_SIGNING_CANCELLED);
    check('initialize: last caller can start normally', (await current.promise).status === 'success' && !page.requests.length);
});

// The first status request starts the app, which can take longer than one attempt.
await scenario('slow app start', async (ditec, page) => {
    let asked = 0;
    page.intercept = (kind) => kind === 'status' && ++asked === 1;
    const init = cbPair();
    ditec.dSigXadesBpJs.initialize(init.callback);
    check('initialize: a silent first status is asked again', (await init.promise).status === 'success' && asked === 2, String(asked));
});

await scenario('silent extension', async (ditec, page) => {
    let asked = 0;
    page.intercept = (kind, request, replyTo) => {
        if (kind !== 'status') return false;
        asked += 1;
        setImmediate(() => replyTo(undefined));
        return true;
    };
    const init = cbPair();
    ditec.dSigXadesBpJs.initialize(init.callback);
    const r = await init.promise;
    check('initialize: a silent extension is reported after four attempts', r.code === -200 && asked === 4
        && r.value.includes('Rozšírenie Chevron7'), JSON.stringify(r));
    check('initialize: a silent extension starts no signature', page.requests.length === 0);
});

await scenario('app reported missing', async (ditec, page) => {
    let asked = 0;
    page.intercept = (kind, request, replyTo) => {
        if (kind !== 'status') return false;
        asked += 1;
        setImmediate(() => replyTo({ ok: false, error: 'Chevron7 nebeží alebo nie je dostupný.' }));
        return true;
    };
    const init = cbPair();
    ditec.dSigXadesBpJs.initialize(init.callback);
    const r = await init.promise;
    check('initialize: a stated reason is shown at once', r.value === 'Chevron7 nebeží alebo nie je dostupný.' && asked === 1, JSON.stringify(r));
});

// --- new branches ---

await scenario('legacy stubs', async (ditec) => {
    check('sign11 stubbed', typeof ditec.dSigXadesJs.sign11 === 'function');
    check('sign20 stubbed', typeof ditec.dSigXadesJs.sign20 === 'function');
    check('getConvertedPDFA present', typeof ditec.dSigXadesBpJs.getConvertedPDFA === 'function');
});

await scenario('XadesBpTxt request', async (ditec, page) => {
    if (typeof ditec.dSigXadesBpJs.addTxtObject !== 'function') {
        check('Bp addTxtObject exists', false);
        return;
    }
    const added = cbPair();
    ditec.dSigXadesBpJs.addTxtObject('poznamka', 'desc', 'Hello world', 'fmt', added.callback);
    check('BpTxt addTxtObject ok', (await added.promise).status === 'success');
    const signed = cbPair();
    ditec.dSigXadesBpJs.sign('sig-6', ditec.dSigXadesBpJs.SHA256, null, { onSuccess: () => {} });
    ditec.dSigXadesBpJs.getSignatureWithASiCEnvelopeBase64(signed.callback);
    const r = await signed.promise;
    check('BpTxt signs', r.status === 'success', JSON.stringify(r));
    const req = page.requests[0] || {};
    check('BpTxt mime', req.payloadMimeType === 'text/plain;base64', req.payloadMimeType);
    check('BpTxt no eform', req.eform == null, JSON.stringify(req.eform));
    check('BpTxt content', Buffer.from(req.content || '', 'base64').toString('utf8') === 'Hello world', req.content);
});

await scenario('XadesBpPng request', async (ditec, page) => {
    if (typeof ditec.dSigXadesBpJs.addPngObject !== 'function') {
        check('Bp addPngObject exists', false);
        return;
    }
    const png = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8BQDwAEhQGAhKmMIQAAAABJRU5ErkJggg==';
    const added = cbPair();
    ditec.dSigXadesBpJs.addPngObject('obrazok', 'desc', png, 'fmt', added.callback);
    check('BpPng addPngObject ok', (await added.promise).status === 'success');
    const signed = cbPair();
    ditec.dSigXadesBpJs.sign('sig-7', ditec.dSigXadesBpJs.SHA256, null, { onSuccess: () => {} });
    ditec.dSigXadesBpJs.getSignatureWithASiCEnvelopeBase64(signed.callback);
    check('BpPng signs', (await signed.promise).status === 'success');
    const req = page.requests[0] || {};
    check('BpPng mime', req.payloadMimeType === 'image/png;base64', req.payloadMimeType);
    check('BpPng no eform', req.eform == null, JSON.stringify(req.eform));
    check('BpPng content passthrough', req.content === png, (req.content || '').slice(0, 20));
});

await scenario('Xades addXmlObject2', async (ditec, page) => {
    if (typeof ditec.dSigXadesJs.addXmlObject2 !== 'function') {
        check('Xades addXmlObject2 exists', false);
        return;
    }
    const added = cbPair();
    ditec.dSigXadesJs.addXmlObject2('form3', 'desc', XML, XSD, NS, 'xsd-ref', XSLT, 'xslt-ref', 'XDC', added.callback);
    check('Xades2Xml addXmlObject2 ok', (await added.promise).status === 'success');
    const signed = cbPair();
    ditec.dSigXadesJs.sign('sig-8', ditec.dSigXadesJs.SHA256, null, { onSuccess: () => {} });
    ditec.dSigXadesJs.getSignedXmlWithEnvelope(signed.callback);
    check('Xades2Xml signs', (await signed.promise).status === 'success');
    const req = page.requests[0] || {};
    check('Xades2Xml identifier', req.eform && req.eform.identifier === NS, req.eform && req.eform.identifier);
    check('Xades2Xml schema reference', req.eform?.schemaIdentifier === 'xsd-ref');
    check('Xades2Xml stylesheet reference', req.eform?.transformationIdentifier === 'xslt-ref');
});

await scenario('Xades addTxt/addPng', async (ditec) => {
    check('Xades addTxtObject exists', typeof ditec.dSigXadesJs.addTxtObject === 'function');
    check('Xades addPngObject exists', typeof ditec.dSigXadesJs.addPngObject === 'function');
});

// --- page-world entry: the manifest runs ditec.js and inject.js with
// `world: "MAIN"`, content.js keeps a <script src> fallback ---

const injectSource = fs.readFileSync(path.join(root, 'Chevron7', 'WebExtension', 'dist', 'inject.js'), 'utf8');

function bareWorld({ storage = {}, browser } = {}) {
    const listeners = new Map();
    const window = {
        localStorage: { getItem: (key) => (key in storage ? storage[key] : null) },
        addEventListener(type, fn) {
            if (!listeners.has(type)) listeners.set(type, []);
            listeners.get(type).push(fn);
        },
        removeEventListener(type, fn) {
            listeners.set(type, (listeners.get(type) || []).filter((f) => f !== fn));
        },
        dispatchEvent(event) {
            for (const fn of listeners.get(event.type) || []) fn(event);
            return true;
        },
    };
    class CustomEvent {
        constructor(type, opts) { this.type = type; this.detail = (opts || {}).detail; }
    }
    const sandbox = { window, CustomEvent, console, btoa, atob, setTimeout, clearTimeout, Map };
    if (browser) sandbox.browser = browser;
    sandbox.globalThis = sandbox;
    vm.createContext(sandbox);
    const run = (src, name) => vm.runInContext(src, sandbox, { filename: name });
    // content.js's check, run from the same window.
    const pong = () => {
        let answered = false;
        const on = () => { answered = true; };
        window.addEventListener('chevron7-pong', on);
        window.dispatchEvent(new CustomEvent('chevron7-ping'));
        window.removeEventListener('chevron7-pong', on);
        return answered;
    };
    return { window, run, pong };
}

{
    const world = bareWorld();
    check('page world: no answer before ditec.js', world.pong() === false);
    world.run(source, 'ditec.js');
    world.run(injectSource, 'inject.js');
    const first = world.window.ditec;
    check('page world: ditec.js defines window.ditec', first && first.isChevron7 === true);
    check('page world: inject.js defines window.chevron7', world.window.chevron7 && world.window.chevron7.isChevron7 === true);
    check('page world: ditec.js answers the ping', world.pong() === true);
    let threw = null;
    try {
        world.run(source, 'ditec.js');
        world.run(injectSource, 'inject.js');
    } catch (e) {
        threw = e;
    }
    check('page world: a second copy leaves quietly', threw === null, String(threw));
    check('page world: a second copy keeps the first object', world.window.ditec === first);
}

{
    const world = bareWorld({ storage: { 'chevron7.siteDisabled': 'true' } });
    world.run(source, 'ditec.js');
    world.run(injectSource, 'inject.js');
    check('switched-off site: no window.ditec', world.window.ditec === undefined);
    check('switched-off site: no window.chevron7', world.window.chevron7 === undefined);
    check('switched-off site: no answer to the ping', world.pong() === false);
}

{
    const world = bareWorld({ browser: { runtime: { id: 'app.slovensko.chevron7.WebExtension' } } });
    world.run(source, 'ditec.js');
    world.run(injectSource, 'inject.js');
    check('isolated world: ditec.js does nothing', world.window.ditec === undefined);
    check('isolated world: inject.js does nothing', world.window.chevron7 === undefined);
    check('isolated world: no answer, so content.js falls back', world.pong() === false);
}

// The real content.js against the same window: it adds the <script src>
// fallback only when ditec.js did not answer from the page world.
const contentSource = fs.readFileSync(path.join(root, 'Chevron7', 'WebExtension', 'dist', 'content.js'), 'utf8');

function runContentScript(world, storage = {}) {
    const added = [];
    const element = () => ({ src: '', async: true, remove() {} });
    const document = {
        createElement: () => element(),
        head: { appendChild: (node) => { added.push(node.src); } },
        documentElement: { appendChild: (node) => { added.push(node.src); } },
    };
    const sandbox = {
        window: Object.assign(world.window, {
            localStorage: {
                getItem: (key) => (key in storage ? storage[key] : null),
                setItem() {},
                removeItem() {},
            },
        }),
        document,
        location: { href: 'https://konto.bratislava.sk/', host: 'konto.bratislava.sk', hostname: 'konto.bratislava.sk' },
        CustomEvent: class { constructor(type, opts) { this.type = type; this.detail = (opts || {}).detail; } },
        console: { log() {}, warn() {}, error() {} },
        browser: {
            runtime: {
                id: 'app.slovensko.chevron7.WebExtension',
                getURL: (file) => `safari-web-extension://test/${file}`,
                onMessage: { addListener() {} },
                sendMessage: async () => ({ ok: true }),
            },
            storage: { local: { get: async () => ({}) } },
        },
    };
    sandbox.globalThis = sandbox;
    vm.createContext(sandbox);
    vm.runInContext(contentSource, sandbox, { filename: 'content.js' });
    return added;
}

{
    const world = bareWorld();
    world.run(source, 'ditec.js');
    const added = runContentScript(world);
    check('content.js: page world answered, no <script> added', added.length === 0, JSON.stringify(added));
}

{
    const world = bareWorld();
    const added = runContentScript(world);
    check('content.js: no answer, adds ditec.js then inject.js', JSON.stringify(added) === JSON.stringify([
        'safari-web-extension://test/ditec.js',
        'safari-web-extension://test/inject.js',
    ]), JSON.stringify(added));
}

{
    const world = bareWorld();
    const added = runContentScript(world, { 'chevron7.siteDisabled': 'true' });
    check('content.js: switched-off site adds nothing', added.length === 0, JSON.stringify(added));
}

{
    const manifest = JSON.parse(fs.readFileSync(path.join(root, 'Chevron7', 'WebExtension', 'dist', 'manifest.json'), 'utf8'));
    const scripts = manifest.content_scripts || [];
    const main = scripts.find((entry) => entry.world === 'MAIN');
    const relay = scripts.find((entry) => (entry.js || []).includes('content.js'));
    check('manifest: ditec.js and inject.js run in the page world', main && JSON.stringify(main.js) === '["ditec.js","inject.js"]', JSON.stringify(main));
    check('manifest: page world at document_start in every frame', main && main.run_at === 'document_start' && main.all_frames === true);
    check('manifest: page world listed before content.js', main && scripts.indexOf(main) < scripts.indexOf(relay));
    check('manifest: page world and relay match the same hosts', main && relay && JSON.stringify(main.matches) === JSON.stringify(relay.matches));
    const mailbox = scripts.find((entry) => (entry.js || []).includes('mailbox.js'));
    check('manifest: the mailbox script runs only at the mailbox', scripts.length === 4 && mailbox
        && JSON.stringify(mailbox.matches) === '["https://schranka3.slovensko.sk/*"]' && mailbox.world !== 'MAIN', JSON.stringify(mailbox));
    const composer = scripts.find((entry) => (entry.js || []).includes('composer.js'));
    check('manifest: the composer script runs only at the composer', composer
        && JSON.stringify(composer.matches) === '["https://message-constructor-web.slovensko.sk/*"]' && composer.world !== 'MAIN', JSON.stringify(composer));
    const accessible = (manifest.web_accessible_resources || [])[0] || {};
    check('manifest: fallback files stay web accessible', (accessible.resources || []).includes('ditec.js') && (accessible.resources || []).includes('inject.js'));
    check('manifest: fallback matches the same hosts', relay && JSON.stringify(accessible.matches) === JSON.stringify(relay.matches));
}

// Simulate Safari losing the content script when LaunchServices registers the app.
// Only the isolated relay is replaced. No document is put in the recovery URL.
async function exerciseRelay(mode) {
    const origin = 'https://eformulare.socpoist.sk';
    const window = new EventTarget();
    const child = new EventTarget();
    const calls = [];
    let loads = 0;
    const frame = {
        contentWindow: child,
        remove() { this.isConnected = false; },
    };
    const document = {
        createElement: () => frame,
        documentElement: { appendChild(node) {
            loads++;
            node.isConnected = true;
            node.contentDocument = { URL: mode === 'redirect' ? origin + '/login' : node.src,
                                     scripts: mode === 'script' ? [{}] : [] };
            node.onload();
        } },
    };
    const context = vm.createContext({
        window, document, console, CustomEvent, atob, btoa,
        location: { origin, hostname: 'eformulare.socpoist.sk' },
        setTimeout: fn => setTimeout(fn, 5), clearTimeout,
    });
    vm.runInContext(source, context);
    const api = window.ditec.dSigXadesBpJs;
    function listen(target, name) {
        target.addEventListener('chevron7-request', ({detail: {id, kind, request}}) => {
            calls.push([name, kind, request]);
            const respond = reply => target.dispatchEvent(new CustomEvent('chevron7-response', { detail: {id, reply} }));
            if (target === window) {
                if (mode === 'refused') return respond({ok: false, error: 'disabled'});
                if (mode === 'silent') return;
                if (mode !== 'rebound' || calls.length === 1) return respond(undefined);
            }
            if (kind === 'status') return respond({ok: true});
            if (kind === 'sign-begin') return respond(mode === 'lost' ? undefined : {ok: true, jobID: 'one'});
            respond({ok: true, done: true, response: JSON.stringify({content: 'signed'})});
        });
    }
    listen(window, 'original');
    listen(child, 'fresh');
    const init = cbPair();
    api.initialize(init.callback);
    const result = await init.promise;
    if (result.status === 'error') return { result, calls, loads, frame };
    if (mode === 'navigated') frame.contentDocument = { URL: frame.src, scripts: [] };
    const add = cbPair();
    api.addPdfObject('doc.pdf', 'desc', b64('%PDF-1.4 fake'), '', 'fmt', 0, false, add.callback);
    await add.promise;
    api.sign('sig', api.SHA256, null, {});
    const signed = cbPair();
    api.getSignatureWithASiCEnvelopeBase64(signed.callback);
    return { result: await signed.promise, calls, loads, frame };
}

for (const mode of ['silent', 'rebound', 'lost', 'navigated', 'redirect', 'script', 'refused']) {
    const { result, calls, loads, frame } = await exerciseRelay(mode);
    const starts = calls.filter(([, kind]) => kind === 'sign-begin');
    const success = mode === 'silent' || mode === 'rebound';
    check('Safari ' + mode + ': callback', result.status === (success ? 'success' : 'error'), result);
    check('Safari ' + mode + ': no duplicate or unintended job',
          starts.length === (success || mode === 'lost' ? 1 : 0) &&
          starts.every(([target]) => target === (mode === 'rebound' ? 'original' : 'fresh')));
    check('Safari ' + mode + ': bounded recovery',
          ['rebound', 'refused'].includes(mode) ? loads === 0 :
          loads === 1 && frame.referrerPolicy === 'no-referrer' &&
          frame.src === 'https://eformulare.socpoist.sk/socpoist-eform-workdesk/help_sk.html');
}

{
    const window = new EventTarget();
    const messages = [];
    const runtime = {
        onMessage: { addListener() {}, removeListener() {} },
        sendMessage: async message => { messages.push(message); return {ok: true}; },
    };
    window.addEventListener('chevron7-ping', () => window.dispatchEvent(new CustomEvent('chevron7-pong')));
    const context = vm.createContext({
        window, CustomEvent, console: { log() {}, warn() {} },
        browser: { runtime, storage: { local: { get: async () => ({}) } } },
        location: new URL('https://eformulare.socpoist.sk/'),
    });
    vm.runInContext(contentSource, context);
    vm.runInContext(contentSource, context);
    window.dispatchEvent(new CustomEvent('chevron7-request', {
        detail: { id: 'one', kind: 'sign-begin', request: '{}' },
    }));
    await new Promise(resolve => setImmediate(resolve));
    check('Safari reinjection: only one content script forwards a job with the real host',
          messages.length === 1 && JSON.parse(messages[0].request).pageHost === 'eformulare.socpoist.sk');
}

if (failures > 0) {
    console.log(`\n${failures} check(s) failed`);
    process.exit(1);
}
console.log('\nditec harness: all green');
