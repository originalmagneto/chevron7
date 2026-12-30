// SPDX-FileCopyrightText: 2026 Marián Čuprík
// SPDX-FileCopyrightText: Slovensko.Digital and contributors to autogram-extension
// SPDX-License-Identifier: EUPL-1.2
//
// Portal contract scenarios: replays the real signer drivers of
// schranka.slovensko.sk and the nove.slovensko.sk message composer
// (DSignerMulti.js), and the signer hook of the eŽaloby bundle, against the
// shipped ditec.js. The portal script runs verbatim, so argument order, callback chaining, the getVersion plugin gate
// and error branching are the portal's own; only the page shell (eDesk,
// MessageBox, jQuery's $.grep) and the Chevron7 app behind the extension
// channel are test doubles. The PFS scenario is a distillation of the
// financnasprava.sk bundle, which cannot be loaded on its own.
//
// Scenarios, document shapes and the PFS distillation are ported from the
// portal contract tests of slovensko-digital/autogram-extension (EUPL-1.2), v4.0.1.
//
// Usage (repo root, no dependencies):
//   Chevron7/scripts/fetch-portal-fixtures.sh
//   node Chevron7/scripts/portal-contract.mjs --require-fixtures
// Omit the flag for a partial offline replay. Failures always exit 1.

import fs from 'node:fs';
import path from 'node:path';
import vm from 'node:vm';
import { fileURLToPath } from 'node:url';

const root = path.dirname(path.dirname(path.dirname(fileURLToPath(import.meta.url))));
const ditecSource = fs.readFileSync(path.join(root, 'Chevron7', 'WebExtension', 'dist', 'ditec.js'), 'utf8');
const fixtureDir = path.join(root, 'Chevron7', '.build', 'portal-fixtures');
const FIXTURES = {
    schranka: path.join(fixtureDir, 'DSignerMulti-schranka.js'),
    nove: path.join(fixtureDir, 'DSignerMulti-nove.js'),
    rpvsBridge: path.join(fixtureDir, 'rpvs-DBridge.min.js'),
    rpvsSign: path.join(fixtureDir, 'rpvs-DitecSign.min.js'),
    kosice: path.join(fixtureDir, 'kosice-signer.js'),
    socpoist: path.join(fixtureDir, 'socpoist-signer.js'),
    ezaloby: path.join(fixtureDir, 'ezaloby-signer.js'),
    dbridge: ['config.js', 'dCommon.min.js', 'dSigXadesBp.min.js'].map((name) => path.join(fixtureDir, `dbridge-${name}`)),
};

const XDC_MIME = 'application/vnd.gov.sk.xmldatacontainer+xml';
const SIGNED = 'c2lnbmVkLWNvbnRhaW5lcg==';

const requireFixtures = process.argv.includes('--require-fixtures');
if (process.argv.slice(2).some((arg) => arg !== '--require-fixtures')) {
    throw new Error('Usage: node scripts/portal-contract.mjs [--require-fixtures]');
}

let skipped = 0;
function haveFixtures(name, ...files) {
    const missing = files.filter((file) => !fs.existsSync(file));
    if (!missing.length) return true;
    skipped += 1;
    console.log(`SKIP: ${name} missing ${missing.map((file) => path.basename(file)).join(', ')}`);
    return false;
}

let failures = 0;
function check(name, cond, extra) {
    if (cond) {
        console.log(`ok: ${name}`);
    } else {
        failures += 1;
        console.log(`FAIL: ${name}${extra !== undefined ? ` (${extra})` : ''}`);
    }
}

// Errors the portal throws from inside a callback (nove's default onError does
// `throw e.code`) surface as uncaught; they are recorded per page, not fatal.
let currentPage = null;
process.on('uncaughtException', (error) => {
    if (currentPage) currentPage.thrown.push(error);
    else throw error;
});
process.on('unhandledRejection', (error) => {
    if (currentPage) currentPage.thrown.push(error);
    else throw error;
});

/**
 * One page: ditec.js plus a fake Chevron7 behind the extension channel.
 * `app.outcome` decides how the next signature ends: 'signed', 'cancelled'
 * (the person closed the panel) or an error message.
 */
function newPage(portalFile, host) {
    const requests = [];
    const app = { outcome: 'signed' };
    const shell = { errors: [], alerts: [], modals: [] };
    const page = { requests, app, shell, thrown: [] };
    const listeners = new Map();
    const realSetTimeout = setTimeout;
    const realSetImmediate = setImmediate;
    const jobs = new Map();

    const window = {
        addEventListener(type, fn) {
            if (!listeners.has(type)) listeners.set(type, []);
            listeners.get(type).push(fn);
        },
        dispatchEvent(event) {
            if (event.type !== 'chevron7-request') {
                for (const fn of listeners.get(event.type) || []) fn(event);
                return true;
            }
            const { id, kind, request } = event.detail || {};
            const reply = (value) => realSetImmediate(() => {
                for (const fn of listeners.get('chevron7-response') || []) fn({ detail: { id, reply: value } });
            });
            if (kind === 'status') {
                reply(app.unavailable ? { ok: false, error: app.unavailable } : { ok: true });
                app.unavailable ||= app.unavailableAfterFirstStatus;
            } else if (kind === 'sign-begin') {
                requests.push(JSON.parse(request));
                const jobID = `job-${requests.length}`;
                jobs.set(jobID, app.outcome);
                reply({ ok: true, jobID });
            } else if (kind === 'sign-result') {
                const outcome = jobs.get(request);
                if (app.lostResults > 0) {
                    app.lostResults -= 1;
                    reply(undefined);
                } else if (outcome === 'signed') {
                    reply({ ok: true, done: true, response: JSON.stringify({ content: SIGNED, signedBy: 'Ing. Ján Testovací', issuedBy: 'Test CA' }) });
                } else if (outcome === 'cancelled') {
                    reply({ ok: false, done: true, cancelled: true, error: 'Podpisovanie ste zrušili.' });
                } else {
                    reply({ ok: false, done: true, error: String(outcome) });
                }
            } else {
                reply({ ok: false, error: `unknown kind ${kind}` });
            }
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
        JSON,
        btoa: (s) => Buffer.from(String(s), 'binary').toString('base64'),
        atob: (s) => Buffer.from(String(s), 'base64').toString('binary'),
        // Shorten portal delays without making a native reply race a 10 ms timeout.
        setTimeout: (fn, ms, ...args) => realSetTimeout(fn, ms >= 6000 ? ms : Math.min(ms || 0, 10), ...args),
        clearTimeout: (...args) => clearTimeout(...args),
    };
    if (host) sandbox.location = { protocol: 'https:', hostname: host };
    sandbox.globalThis = sandbox;
    vm.createContext(sandbox);
    vm.runInContext(ditecSource, sandbox, { filename: 'ditec.js' });
    page.ditec = sandbox.window.ditec;
    page.sandbox = sandbox;

    if (portalFile) {
        const code = fs.readFileSync(portalFile, 'utf8').replace(/^﻿/, '');
        const eDesk = {
            core: {
                modalShow: (id) => shell.modals.push(`show:${id}`),
                modalClose: (id) => shell.modals.push(`close:${id}`),
                compareVersions,
            },
        };
        const MessageBox = { displayError: (message) => shell.errors.push(String(message)) };
        const $ = { grep: (array, fn) => array.filter((item, index) => fn(item, index)) };
        const alert = (message) => shell.alerts.push(String(message));
        const factory = vm.runInContext(
            `(function (ditec, eDesk, MessageBox, $, alert) {\n${code}\n;return { DSigner: DSigner, Callback: Callback };\n})`,
            sandbox,
            { filename: path.basename(portalFile) },
        );
        page.portal = factory(page.ditec, eDesk, MessageBox, $, alert);
    }
    currentPage = page;
    return page;
}

function compareVersions(a, b) {
    const as = String(a).split('.').map(Number);
    const bs = String(b).split('.').map(Number);
    for (let i = 0; i < Math.max(as.length, bs.length); i++) {
        const diff = (as[i] ?? 0) - (bs[i] ?? 0);
        if (diff !== 0) return diff < 0 ? -1 : 1;
    }
    return 0;
}

const settle = (ms = 80) => new Promise((resolve) => setTimeout(resolve, ms));
const b64 = (s) => Buffer.from(s, 'utf8').toString('base64');

function sign(page, request) {
    const out = { result: 'not-called' };
    const signer = new page.portal.DSigner();
    signer.sign(request, (result) => { out.result = result; });
    return out;
}

/** eDesk XDC document as the schranka and nove backends build it. */
function xdcDocument(objectId = 'form-object') {
    return {
        IsXml: true,
        XmlFormId: XDC_MIME,
        ObjectId: objectId,
        Description: 'Všeobecná agenda',
        Uri: 'http://data.gov.sk/doc/eform/App.GeneralAgenda/1.9',
        Data: b64('<XMLDataContainer><XMLData/></XMLDataContainer>'),
        Xsd: '<xs:schema/>',
        Xslt: '<xsl:stylesheet/>',
    };
}

/** eDesk PDF attachment, already PDF/A, so the portal skips the conversion. */
function pdfDocument(objectId = 'priloha.pdf') {
    return {
        IsXml: false,
        IsContainerContent: true,
        ObjectId: objectId,
        Description: 'PDF',
        Uri: 'http://data.gov.sk/def/document/pdf',
        Data: b64('%PDF-1.7 priloha'),
        PdfReqLevel: 0,
    };
}

/** eDesk plain XML form, signed through the 15-argument addXmlObject. */
function plainXmlDocument(objectId = 'plain-xml-object') {
    return {
        IsXml: true,
        XmlFormId: 'http://schemas.gov.sk/form/App.GeneralAgenda/1.9',
        XmlFormVersion: '1.9',
        ObjectId: objectId,
        Description: 'Všeobecná agenda',
        Uri: 'http://data.gov.sk/doc/eform/App.GeneralAgenda/1.9',
        Data: '<GeneralAgenda/>',
        Xsd: '<xs:schema/>',
        XsdUri: 'http://schemas.gov.sk/form/App.GeneralAgenda/1.9/form.xsd',
        Xslt: '<xsl:stylesheet/>',
        XsltUri: 'http://schemas.gov.sk/form/App.GeneralAgenda/1.9/form.xslt',
        XsltIsHtml: false,
        Language: 'sk',
        TargetEnvironment: '',
        EmbedSchemaAndTransformation: false,
    };
}

const asicRequest = (documents) => ({ SignatureType: 'ASiC', SignatureId: 'Signature-1', Documents: documents });
const xadesRequest = (version, documents) => ({
    SignatureType: 'XAdES',
    SignatureId: 'Signature-1',
    XadesZepSignatureVersion: version,
    Documents: documents.map((d) => ({ ...d, XadesZepXMLVerificationDataVersion: '1.0' })),
});

// The portal shows OLD_DSIGNER ("Nainštalujte si najnovší ...") when getVersion
// is not the plugin JSON it parses.
const oldSignerShown = (page) => page.shell.errors.some((e) => e.includes('najnovší'))
    || page.thrown.some((e) => e instanceof SyntaxError);

async function portalScenarios(name, file) {
    if (!haveFixtures(name, file)) return;
    // nove's default onError throws the bare code instead of opening a dialog.
    const showsDialog = name === 'schranka';
    const failedVisibly = (page, text) => showsDialog
        ? page.shell.errors.some((e) => e.includes(text))
        : page.thrown.some((e) => e === -200);

    {
        const page = newPage(file);
        const out = sign(page, asicRequest([xdcDocument()]));
        await settle();
        check(`${name}: XDC form passes the getVersion plugin gate`, !oldSignerShown(page), JSON.stringify(page.shell.errors) + page.thrown.map(String));
        const req = page.requests[0] || {};
        const eform = req.eform || {};
        check(`${name}: XDC form signs`, out.result === SIGNED && page.requests.length === 1,
            JSON.stringify({ result: out.result, errors: page.shell.errors, thrown: page.thrown.map(String) }));
        check(`${name}: XDC form is sent as it is`, req.content === xdcDocument().Data
            && req.payloadMimeType === `${XDC_MIME};base64` && req.filename === 'form-object.xdcf',
            JSON.stringify({ filename: req.filename, mime: req.payloadMimeType }));
        check(`${name}: XDC form identifier is the portal's Uri`, eform.identifier === xdcDocument().Uri, eform.identifier);
        check(`${name}: XDC form carries the portal's schema and transformation`, eform.schema === '<xs:schema/>'
            && eform.transformation === '<xsl:stylesheet/>', JSON.stringify(eform));
    }

    {
        const page = newPage(file);
        const out = sign(page, asicRequest([xdcDocument(), pdfDocument()]));
        await settle();
        const req = page.requests[0] || {};
        const attachments = req.attachments || [];
        check(`${name}: an XDC form with a PDF signs as one container`, out.result === SIGNED && page.requests.length === 1,
            JSON.stringify({ result: out.result, errors: page.shell.errors, thrown: page.thrown.map(String) }));
        check(`${name}: the PDF carries the request, the form follows`, req.filename === 'priloha.pdf' && req.container === 'ASiC_E'
            && attachments.length === 1 && attachments[0].filename === 'form-object.xdcf'
            && attachments[0].payloadMimeType === `${XDC_MIME};base64`,
            JSON.stringify({ filename: req.filename, attachments: attachments.map((a) => a.filename) }));
    }

    {
        const page = newPage(file);
        const out = sign(page, asicRequest([plainXmlDocument()]));
        await settle();
        const req = page.requests[0] || {};
        const eform = req.eform || {};
        check(`${name}: plain XML form signs`, out.result === SIGNED, JSON.stringify({ result: out.result, errors: page.shell.errors, thrown: page.thrown.map(String) }));
        check(`${name}: plain XML mime`, req.payloadMimeType === 'application/xml;base64', req.payloadMimeType);
        check(`${name}: plain XML identifier keeps its version`, eform.identifier === 'http://schemas.gov.sk/form/App.GeneralAgenda/1.9', eform.identifier);
        check(`${name}: plain XML schema and transformation references`, eform.schemaIdentifier === 'http://schemas.gov.sk/form/App.GeneralAgenda/1.9/form.xsd'
            && eform.transformationIdentifier === 'http://schemas.gov.sk/form/App.GeneralAgenda/1.9/form.xslt', JSON.stringify(eform));
        check(`${name}: plain XML media destination constant`, eform.transformationMediaDestinationTypeDescription === 'TXT', eform.transformationMediaDestinationTypeDescription);
        check(`${name}: plain XML schemas referenced, not embedded`, eform.embedUsedSchemas === false, String(eform.embedUsedSchemas));
    }

    {
        const page = newPage(file);
        page.app.outcome = 'cancelled';
        const out = sign(page, asicRequest([plainXmlDocument()]));
        await settle();
        check(`${name}: cancellation stays silent`, out.result === 'not-called' && page.shell.errors.length === 0
            && page.shell.alerts.length === 0 && page.thrown.length === 0, JSON.stringify({ errors: page.shell.errors, thrown: page.thrown.map(String) }));
    }

    {
        const page = newPage(file);
        page.app.outcome = 'podpisovanie zlyhalo';
        const out = sign(page, asicRequest([plainXmlDocument()]));
        await settle();
        check(`${name}: a failed signature reaches the portal`, out.result === 'not-called' && failedVisibly(page, 'podpisovanie zlyhalo'),
            JSON.stringify({ errors: page.shell.errors, thrown: page.thrown.map(String) }));
    }

    {
        const page = newPage(file);
        const out = sign(page, asicRequest([plainXmlDocument('doc-1'), plainXmlDocument('doc-2')]));
        await settle();
        check(`${name}: several plain XML forms are refused, none is signed`, out.result === 'not-called' && page.requests.length === 0
            && failedVisibly(page, 'formulár'), JSON.stringify({ requests: page.requests.length, errors: page.shell.errors, thrown: page.thrown.map(String) }));
        const retry = sign(page, asicRequest([plainXmlDocument('doc-1')]));
        await settle();
        check(`${name}: one document signs after the refusal`, retry.result === SIGNED && page.requests.length === 1, String(retry.result));
    }

    for (const [first, label] of [['podpisovanie zlyhalo', 'a failed'], ['cancelled', 'a cancelled']]) {
        const page = newPage(file);
        page.app.outcome = first;
        sign(page, asicRequest([plainXmlDocument()]));
        await settle();
        const errors = page.shell.errors.length;
        const thrown = page.thrown.length;
        page.app.outcome = 'signed';
        const retry = sign(page, asicRequest([plainXmlDocument()]));
        await settle();
        check(`${name}: a retry after ${label} signature signs`, retry.result === SIGNED
            && page.shell.errors.length === errors && page.thrown.length === thrown,
            JSON.stringify({ result: retry.result, errors: page.shell.errors, thrown: page.thrown.map(String) }));
    }

    {
        const page = newPage(file);
        const out = sign(page, xadesRequest('1.0', [plainXmlDocument()]));
        await settle();
        check(`${name}: XAdES envelope 1.0 signs`, out.result === SIGNED && page.shell.errors.length === 0 && page.thrown.length === 0,
            JSON.stringify({ result: out.result, errors: page.shell.errors, thrown: page.thrown.map(String) }));
    }

    for (const [version, method] of [['1.1', 'sign11'], ['2.0', 'sign20']]) {
        const page = newPage(file);
        const out = sign(page, xadesRequest(version, [plainXmlDocument()]));
        await settle();
        check(`${name}: XAdES envelope ${version} fails visibly through ${method}`, out.result === 'not-called' && page.requests.length === 0
            && failedVisibly(page, method), JSON.stringify({ errors: page.shell.errors, thrown: page.thrown.map(String) }));
    }
}

/**
 * The nove.slovensko.sk composer since its 2026-10-05 build: it passes an error
 * callback as the third argument, so DSignerMulti routes every failure there
 * (code 1 for a cancel, which the composer treats as "closed", any other code
 * with the message) instead of throwing it, and it sets the language before
 * signing. Mirrors the composer's call in its apiClient bundle.
 */
function signWithErrorCallback(page, request, language) {
    const out = { result: 'not-called', error: null };
    const signer = new page.portal.DSigner();
    if (language && typeof signer.setLanguage === 'function') signer.setLanguage(language);
    signer.sign(request, (result) => { out.result = result; }, (code, message) => { out.error = { code, message }; });
    return out;
}

async function noveComposerScenarios(file) {
    if (!haveFixtures('nove composer', file)) return;
    const clean = (page) => page.thrown.length === 0 && page.shell.errors.length === 0 && page.shell.alerts.length === 0;
    const dump = (page, out) => JSON.stringify({ result: out.result, error: out.error, requests: page.requests.length, thrown: page.thrown.map(String) });

    {
        const page = newPage(file);
        const out = signWithErrorCallback(page, asicRequest([xdcDocument()]), 'sk');
        await settle();
        check('nove composer: an XDC form signs with the language set', out.result === SIGNED && out.error === null
            && page.requests.length === 1 && clean(page), dump(page, out));
    }

    {
        const page = newPage(file);
        page.app.outcome = 'cancelled';
        const out = signWithErrorCallback(page, asicRequest([xdcDocument()]), 'sk');
        await settle();
        check('nove composer: a cancel reaches the error callback with code 1', out.result === 'not-called'
            && out.error && out.error.code === 1 && clean(page), dump(page, out));
    }

    {
        const page = newPage(file);
        page.app.outcome = 'podpisovanie zlyhalo';
        const out = signWithErrorCallback(page, asicRequest([xdcDocument()]), 'sk');
        await settle();
        check('nove composer: a failure reaches the error callback with its message', out.result === 'not-called'
            && out.error && out.error.code === -200 && String(out.error.message).includes('podpisovanie zlyhalo')
            && clean(page), dump(page, out));
        page.app.outcome = 'signed';
        const retry = signWithErrorCallback(page, asicRequest([xdcDocument()]), 'sk');
        await settle();
        check('nove composer: a retry after a failure signs', retry.result === SIGNED && page.requests.length === 2, dump(page, retry));
    }

    {
        // The composer's backend decides AddTimestamp; with it the portal asks the
        // signer for a timestamp request over the data objects, gets the response
        // from its own TSA and submits it before sign(). Chevron7 cannot take part,
        // so the request is refused visibly and nothing is signed.
        const page = newPage(file);
        let tsaAsked = false;
        const request = {
            ...asicRequest([xdcDocument()]),
            AddTimestamp: true,
            TimeStampPolicy: '',
            TimeStampNonce: 0,
            GetTsaResponse: (requestB64, onResponse) => { tsaAsked = true; onResponse('', null); },
        };
        const out = signWithErrorCallback(page, request, 'sk');
        await settle();
        check('nove composer: a portal timestamp is refused visibly, nothing is signed', out.result === 'not-called'
            && out.error && String(out.error.message).includes('časov') && !tsaAsked
            && page.requests.length === 0 && clean(page), dump(page, out));
        const retry = signWithErrorCallback(page, asicRequest([xdcDocument()]), 'sk');
        await settle();
        check('nove composer: a signature without the timestamp signs after the refusal', retry.result === SIGNED
            && page.requests.length === 1 && clean(page), dump(page, retry));
    }
}

// --- financnasprava.sk (PFS EKR2, ASiC) ---

/** Verbatim from the PFS bundle (fallback branch: no X509SubjectName tag). */
function getUserNameFromSignature(signature) {
    let userStart = signature.indexOf('X509SubjectName>');
    if (userStart == -1) {
        userStart = signature.indexOf('CN=');
        let userEnd = signature.indexOf(',', userStart + 1);
        if (userEnd == -1) {
            userEnd = signature.indexOf('<', userStart + 1);
            if (userEnd == -1) return signature.substring(userStart + 3);
        }
        return signature.substring(userStart + 3, userEnd);
    }
    const user = signature.substring(userStart, signature.indexOf('X509SubjectName>', userStart + 1));
    userStart = user.indexOf('CN=');
    let userEnd = user.indexOf(',', userStart + 1);
    if (userEnd == -1) userEnd = user.indexOf('<', userStart + 1);
    return user.substring(userStart + 3, userEnd);
}

/** The EKR2 signing sequence as the PFS bundle performs it (Podanie.prototype.Sign). */
function pfsSignFlow(ditec, form) {
    return new Promise((resolve, reject) => {
        const callback = (onSuccess) => ({ onSuccess, onError: reject });
        if (!ditec.dSigXadesBpJs._ready) {
            reject(new Error('PFS would run detectSupportedPlatforms + deploy'));
            return;
        }
        let objectFormatIdentifier = form.xdcNamespaceUri;
        const values = form.xdcNamespaceUri.split('/');
        if (values.length > 1 && form.xdcVersion !== values[values.length - 1]) {
            objectFormatIdentifier = form.xdcNamespaceUri + '/' + form.xdcVersion;
        }
        ditec.dSigXadesBpJs.initialize(callback(() => {
            ditec.dSigXadesBpJs.addXmlObject('Object' + form.objectId, form.objectDescription, objectFormatIdentifier,
                form.contentXml, form.xdcNamespaceUri, form.xdcVersion, form.contentXsd, form.xsdReference,
                form.contentXslt, form.xslReference, 'TXT', '', '', true,
                'http://data.gov.sk/def/container/xmldatacontainer+xml/1.1',
                callback(() => {
                    ditec.dSigXadesBpJs.sign('SignatureId20260710120000', ditec.dSigXadesBpJs.SHA256, '', callback(() => {
                        ditec.dSigXadesBpJs.getSignerIdentification(callback((name) => {
                            const username = getUserNameFromSignature(String(name));
                            ditec.dSigXadesBpJs.getSignatureWithASiCEnvelopeBase64(callback((signature) => {
                                resolve({ username, signature: String(signature) });
                            }));
                        }));
                    }));
                }));
        }));
    });
}

const PFS_FORM = {
    objectId: '123',
    objectDescription: 'Daňové priznanie k DPH',
    xdcNamespaceUri: 'http://ekrform.financnasprava.sk/Formulare/dphv17',
    xdcVersion: '1.5',
    contentXml: '<dokument/>',
    contentXsd: '<xs:schema/>',
    xsdReference: 'http://ekrform.financnasprava.sk/Formulare/dphv17/form.xsd',
    contentXslt: '<xsl:stylesheet/>',
    xslReference: 'http://ekrform.financnasprava.sk/Formulare/dphv17/form.xsl',
};

async function pfsScenario() {
    const page = newPage(null);
    try {
        const { username, signature } = await pfsSignFlow(page.ditec, PFS_FORM);
        const req = page.requests[0] || {};
        check('pfs: signs', signature === SIGNED, signature);
        check('pfs: one signature serves the signer name and the container', page.requests.length === 1,
            String(page.requests.length));
        check('pfs: identifier gets the version appended', req.eform && req.eform.identifier === 'http://ekrform.financnasprava.sk/Formulare/dphv17/1.5',
            req.eform && req.eform.identifier);
        check('pfs: the signer name is the signing certificate\'s', username === 'Ing. Ján Testovací', JSON.stringify(username));
        check('pfs: signed as XAdES in ASiC-E', req.container === 'ASiC_E' && req.signatureLevel === 'XAdES_BASELINE_B',
            JSON.stringify({ container: req.container, level: req.signatureLevel }));
    } catch (error) {
        check('pfs: flow completes', false, String(error && error.message ? error.message : error));
    }

    // The next return starts afresh: the cached signature is never handed over twice.
    try {
        await pfsSignFlow(page.ditec, PFS_FORM);
        check('pfs: a second return signs again', page.requests.length === 2, String(page.requests.length));
    } catch (error) {
        check('pfs: a second return completes', false, String(error && error.message ? error.message : error));
    }

    const early = newPage(null);
    const name = await new Promise((resolve) => early.ditec.dSigXadesBpJs.getSignerIdentification({
        onSuccess: resolve, onError: (error) => resolve(`error: ${error && error.message}`),
    }));
    const parsed = getUserNameFromSignature(String(name));
    check('pfs: without sign() the placeholder parses to a usable name and nothing is signed',
        early.requests.length === 0 && parsed.length > 0 && !parsed.includes('=') && parsed === parsed.trim(),
        JSON.stringify({ name, requests: early.requests.length }));

    const cancelled = newPage(null);
    cancelled.app.outcome = 'cancelled';
    try {
        await pfsSignFlow(cancelled.ditec, PFS_FORM);
        check('pfs: a cancel in the panel fails the signer name', false, 'flow completed');
    } catch (error) {
        check('pfs: a cancel in the panel fails the signer name with code 1',
            error && error.name === 'DitecError' && error.code === 1 && cancelled.requests.length === 1,
            JSON.stringify({ name: error && error.name, code: error && error.code, requests: cancelled.requests.length }));
    }
    cancelled.app.outcome = 'signed';
    try {
        const retry = await pfsSignFlow(cancelled.ditec, PFS_FORM);
        check('pfs: a retry after a cancel signs', retry.signature === SIGNED && cancelled.requests.length === 2,
            String(cancelled.requests.length));
    } catch (error) {
        check('pfs: a retry after a cancel completes', false, String(error && error.message ? error.message : error));
    }
}

// --- rpvs.gov.sk (eSluzby, D.Bridge 1 bundled by the portal) ---
//
// RPVS loads its own DBridge.min.js and drives dSigXadesBpJs from
// DitecSign.min.js: deploy, then addXmlObject (a form built from XML, schema and
// transformation in base64, includeRefs true) or addXmlObject2 (a finished XDC),
// sign() and getSignatureWithASiCEnvelopeBase64 once sign() answers with nothing.
// Both scripts run verbatim as page scripts; only jQuery and the page are doubles.

// These three statements in the pinned scripts extend read-only adapter
// objects. Browsers continue to the next script after the conflict. A change
// of statement, location or error needs a new review of the portal script.
const prototypeError = "Cannot read properties of undefined (reading 'prototype')";
const bridgeConflicts = new Map([
    ['rpvs-DBridge.min.js', ['1:4244', prototypeError]], // ditec.utils.ChainedCallback.prototype
    ['dbridge-dCommon.min.js', ['7:13', "Cannot assign to read only property 'utils' of object '#<Object>'"]],
    ['dbridge-dSigXadesBp.min.js', ['352:31', prototypeError]], // ditec.AbstractDotNetWrapper.prototype
]);

function runBridge(file, sandbox) {
    const filename = path.basename(file);
    const script = new vm.Script(fs.readFileSync(file, 'utf8'), { filename });
    try {
        script.runInContext(sandbox);
    } catch (error) {
        const conflict = bridgeConflicts.get(filename);
        if (!conflict || error?.name !== 'TypeError' || error.message !== conflict[1]
            || !error.stack?.includes(`    at ${filename}:${conflict[0]}\n`)
            || !Object.isFrozen(sandbox.ditec.utils)) throw error;
    }
}

async function rpvsScenarios() {
    if (!haveFixtures('rpvs', FIXTURES.rpvsBridge, FIXTURES.rpvsSign)) return;
    const page = newPage(null);
    const sb = page.sandbox;
    const dom = { hide() {}, removeAttr() { return dom; }, data() { return undefined; } };
    sb.$ = Object.assign(() => dom, { toaster() {} });
    sb.navigator = { userAgent: 'Mozilla/5.0 (Macintosh) Safari/605.1.15', platform: 'MacIntel' };
    // A page script's bare `ditec` is window.ditec in a browser.
    sb.ditec = page.ditec;
    const ours = page.ditec.dSigXadesBpJs;

    runBridge(FIXTURES.rpvsBridge, sb);
    check('rpvs: D.Bridge leaves the adapter ours', sb.ditec === page.ditec && page.ditec.dSigXadesBpJs === ours);

    vm.runInContext(fs.readFileSync(FIXTURES.rpvsSign, 'utf8'), sb, { filename: 'rpvs-DitecSign.min.js' });
    const signer = new sb.Rpvs.App.ElektronickeSluzby.DitecSign();
    signer.init('http://www.rpvs.gov.sk/policy');
    let deployed = null;
    signer.Deploy((ok) => { deployed = ok; });
    await settle(30);
    check('rpvs: deploy succeeds without Java', deployed === true && signer.IsInitialized() === true, deployed);

    const results = [];
    signer.SignXmlData('Oznamenie', 'Oznámenie o overení', 'RPVS_Oznamenie', '1.0',
        '<Oznamenie xmlns="http://www.rpvs.gov.sk/oznamenie"/>', b64('<xs:schema/>'), b64('<xsl:stylesheet/>'),
        'http://www.rpvs.gov.sk/oznamenie', 'http://www.rpvs.gov.sk/oznamenie.xsd', 'http://www.rpvs.gov.sk/oznamenie.xsl',
        (el, result) => results.push(result), 'button');
    await settle(300);
    const form = page.requests[0] || {};
    const eform = form.eform || {};
    check('rpvs: form returns the signed ASiC-E', results[0] === SIGNED, results[0]);
    check('rpvs: form is built from its XML into an ASiC-E',
        form.payloadMimeType === 'application/xml;base64' && form.container === 'ASiC_E'
        && form.signatureLevel === 'XAdES_BASELINE_B', JSON.stringify(form).slice(0, 200));
    check('rpvs: form keeps identifier, decoded schema and references',
        eform.identifier === 'RPVS_Oznamenie/1.0' && eform.schema === '<xs:schema/>'
        && eform.transformation === '<xsl:stylesheet/>' && eform.embedUsedSchemas === false
        && eform.transformationMediaDestinationTypeDescription === 'HTML' && eform.transformationLanguage === 'sk',
        JSON.stringify(eform));

    signer.SignXmlContainer({
        ObjectId: 'Dokument', Description: 'Dokument', NamespaceUri: 'http://www.rpvs.gov.sk/oznamenie',
        XmlDataContainer: b64('<xdc:XMLDataContainer/>'), Xsd: b64('<xs:schema/>'), Xsl: b64('<xsl:stylesheet/>'),
    }, (el, result) => results.push(result), 'button');
    await settle(300);
    const container = page.requests[1] || {};
    check('rpvs: finished XDC returns the signed ASiC-E', results[1] === SIGNED, results[1]);
    check('rpvs: finished XDC is signed as it is',
        container.payloadMimeType === XDC_MIME + ';base64' && container.content === b64('<xdc:XMLDataContainer/>')
        && container.container === 'ASiC_E', JSON.stringify(container).slice(0, 200));
}

// --- www.esluzbykosice.sk (D.Bridge 1 and the ui.Signer widget inline) ---
//
// Every e-form page carries one inline script: D.Bridge first, then the
// portal's jQuery widget. On any other portal D.Bridge stops at the frozen
// ditec.utils, which here would take the widget down with it, so ditec.js lets
// ditec.utils take D.Bridge's new members on this host only. The widget's
// default container "xxades" signs through dSigXadesJs: addXmlObject2 (nine
// arguments), sign, getSignedXmlWithEnvelopeBase64; it names each signature
// with ditec.utils.generateGuid and reads errors with isDitecError.

async function kosiceScenarios() {
    if (!haveFixtures('kosice', FIXTURES.kosice)) return;
    const source = fs.readFileSync(FIXTURES.kosice, 'utf8');

    // Elsewhere ditec.utils stays frozen, and this script stops inside D.Bridge.
    const other = newPage(null, 'eform.esluzbykosice.sk');
    check('kosice: ditec.utils stays frozen on other hosts', Object.isFrozen(other.ditec.utils));

    const page = newPage(null, 'www.esluzbykosice.sk');
    const sb = page.sandbox;
    const widgets = {};
    const jQuery = function () { return jQuery; };
    jQuery.widget = (name, prototype) => { widgets[name] = prototype; const [ns, w] = name.split('.'); jQuery[ns] = jQuery[ns] || {}; jQuery[ns][w] = {}; };
    jQuery.extend = (target, ...sources) => Object.assign(target, ...sources);
    jQuery.isFunction = (fn) => typeof fn === 'function';
    sb.jQuery = jQuery;
    sb.$ = jQuery;
    sb.navigator = { userAgent: 'Mozilla/5.0 (Macintosh) Safari/605.1.15', platform: 'MacIntel' };
    sb.ditec = page.ditec;
    const bp = page.ditec.dSigXadesBpJs;
    const xades = page.ditec.dSigXadesJs;
    const utilsBefore = { ...page.ditec.utils };

    let loadError = null;
    try {
        vm.runInContext(source, sb, { filename: 'kosice-signer.js' });
    } catch (error) {
        loadError = error;
    }
    check('kosice: the inline script runs to its end', loadError === null && typeof sb.initializeSignerVariables === 'function',
        loadError && loadError.message);
    check('kosice: the signer widget is registered', typeof (widgets['ui.Signer'] || {})._sign === 'function'
        && jQuery.lomtec.signer.container === 'xxades');
    check('kosice: both adapters stay ours', page.ditec.dSigXadesBpJs === bp && page.ditec.dSigXadesJs === xades);
    check('kosice: D.Bridge adds members but replaces none of ours',
        Object.keys(utilsBefore).every((name) => page.ditec.utils[name] === utilsBefore[name])
        && typeof page.ditec.utils.ChainedCallback === 'function', Object.keys(page.ditec.utils).length);
    const guid = page.ditec.utils.generateGuid();
    check('kosice: generateGuid names a signature', /^[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}$/.test(guid), guid);

    // The widget's xxades flow, in its own argument order.
    const step = (fn) => new Promise((resolve) => fn({ onSuccess: (value) => resolve(['ok', value]), onError: (error) => resolve(['error', error]) }));
    const deployed = await step((cb) => xades.deploy({ platforms: jQuery.lomtec.signer.platforms }, cb));
    await step((cb) => xades.setLanguage('SK', cb));
    await step((cb) => xades.initialize(cb));
    await step((cb) => xades.addXmlObject2('Formular', 'Daň za psa', '<Priznanie xmlns="urn:kosice:pes"/>', '<xs:schema/>',
        'urn:kosice:pes', 'http://kosice/pes.xsd', '<xsl:stylesheet/>', 'http://kosice/pes.xsl', 'HTML', cb));
    const signed = await step((cb) => xades.sign('signature_' + guid, jQuery.lomtec.signer.hash, jQuery.lomtec.signer.policy, cb));
    const envelope = await step((cb) => xades.getSignedXmlWithEnvelopeBase64(cb));
    const request = page.requests[0] || {};
    check('kosice: deploy and sign need no Java', deployed[0] === 'ok' && signed[0] === 'ok', JSON.stringify([deployed, signed]));
    check('kosice: the envelope getter returns the signature', envelope[0] === 'ok' && envelope[1] === SIGNED, JSON.stringify(envelope));
    check('kosice: the form is signed from its XML as upstream does', request.payloadMimeType === 'application/xml;base64'
        && request.container === 'ASiC_E' && (request.eform || {}).identifier === 'urn:kosice:pes'
        && (request.eform || {}).schema === '<xs:schema/>', JSON.stringify(request).slice(0, 240));

    // The widget's "view" action deploys D.Viewer, which D.Bridge would build
    // with a launcher behind it; here it fails like any unsupported component.
    const viewer = await step((cb) => page.ditec.dViewerJs.deploy({ platforms: jQuery.lomtec.signer.platforms }, cb));
    check('kosice: D.Viewer answers with a DitecError, never a launcher',
        viewer[0] === 'error' && page.ditec.utils.isDitecError(viewer[1]) && page.requests.length === 1, JSON.stringify(viewer));
    check('kosice: no viewer stub on other hosts', other.ditec.dViewerJs === undefined);

    page.app.outcome = 'cancelled';
    await step((cb) => xades.initialize(cb));
    await step((cb) => xades.addXmlObject2('Formular', 'Daň za psa', '<Priznanie/>', '', 'urn:kosice:pes', '', '', '', 'HTML', cb));
    await step((cb) => xades.sign('signature_' + page.ditec.utils.generateGuid(), '', '', cb));
    const cancelled = await step((cb) => xades.getSignedXmlWithEnvelopeBase64(cb));
    check('kosice: a cancel reaches the widget as DitecError code 1',
        cancelled[0] === 'error' && page.ditec.utils.isDitecError(cancelled[1]) && cancelled[1].code === 1, JSON.stringify(cancelled));

    // The widget's xasic flow, in its own argument order: xdcIdentifier and
    // xdcVersion stay empty, the form is named by objectFormatIdentifier.
    page.app.outcome = 'signed';
    const formID = 'http://schemas.gov.sk/form/esmao.eforms.kosice.egov_1985/201501.4';
    const before = page.requests.length;
    await step((cb) => bp.initialize(cb));
    const added = await step((cb) => bp.addXmlObject('Formular', 'XML', formID, '<Priznanie xmlns="urn:kosice:pes"/>', '', '',
        '<xs:schema/>', 'http://kosice/pes.xsd', '<xsl:stylesheet/>', 'http://kosice/pes.xsl', 'HTML', 'SK', '', true,
        'http://data.gov.sk/def/container/xmldatacontainer+xml/1.0', cb));
    const bpSigned = await step((cb) => bp.sign('signature_' + page.ditec.utils.generateGuid(), jQuery.lomtec.signer.hash, jQuery.lomtec.signer.policy, cb));
    const asic = await step((cb) => bp.getSignatureWithASiCEnvelopeBase64(cb));
    const bpRequest = page.requests[before] || {};
    check('kosice xasic: the ASiC getter returns the signature', added[0] === 'ok' && bpSigned[0] === 'ok'
        && asic[0] === 'ok' && asic[1] === SIGNED, JSON.stringify([added, bpSigned, asic]).slice(0, 240));
    check('kosice xasic: the form is named by objectFormatIdentifier', (bpRequest.eform || {}).identifier === formID,
        JSON.stringify(bpRequest.eform || {}).slice(0, 240));
}

// --- konto.bratislava.sk (D.Bridge 1 from slovensko.sk, one script per file) ---
//
// The city account (bratislava/konto.bratislava.sk, next/src/components/forms/
// signer) loads config.js, dCommon.min.js and dSigXadesBp.min.js from
// slovensko.sk one after another as separate <Script> elements and goes on in
// each one's load event, which fires even when the file throws while it runs.
// Then useFormSignerLoader asks detectSupportedPlatforms and useFormSigner runs
// deploy, initialize, addXmlObject (15 arguments and a callback), sign and
// getSignatureWithASiCEnvelopeBase64. A distillation of that order; the D.Bridge
// files are the real ones.

async function bratislavaScenarios() {
    if (!haveFixtures('bratislava', ...FIXTURES.dbridge)) return;
    const page = newPage(null, 'konto.bratislava.sk');
    const sb = page.sandbox;
    sb.navigator = { userAgent: 'Mozilla/5.0 (Macintosh) Safari/605.1.15', platform: 'MacIntel' };
    sb.ditec = page.ditec;
    const bp = page.ditec.dSigXadesBpJs;
    for (const file of FIXTURES.dbridge) runBridge(file, sb);
    check('bratislava: ditec.utils stays frozen and the adapter ours', sb.ditec === page.ditec && Object.isFrozen(page.ditec.utils) && page.ditec.dSigXadesBpJs === bp);

    const step = (fn) => new Promise((resolve) => fn({ onSuccess: (value) => resolve(['ok', value]), onError: (error) => resolve(['error', error]) }));
    const platforms = await step((cb) => page.ditec.dSigXadesBpJs.detectSupportedPlatforms(null, cb));
    check('bratislava: the loader finds a supported platform', platforms[0] === 'ok' && Array.isArray(platforms[1]) && platforms[1].length > 0,
        JSON.stringify(platforms));
    const deployed = await step((cb) => bp.deploy({ platforms: platforms[1] }, cb));
    await step((cb) => bp.initialize(cb));
    const added = await step((cb) => bp.addXmlObject('form', 'Priznanie k dani z nehnuteľností', 'https://data.slovensko.sk/form/ba',
        '<Priznanie xmlns="urn:ba:dzn"/>', 'App.DZN', '1.0', b64('<xs:schema/>'), 'http://ba/dzn.xsd', b64('<xsl:stylesheet/>'),
        'http://ba/dzn.xsl', 'HTML', 'sk', '', false, 'http://data.gov.sk/def/container/xmldatacontainer+xml/1.1', cb));
    const signed = await step((cb) => bp.sign('signature-1', '', '', cb));
    const envelope = await step((cb) => bp.getSignatureWithASiCEnvelopeBase64(cb));
    const request = page.requests[0] || {};
    check('bratislava: deploy, add and sign succeed', deployed[0] === 'ok' && added[0] === 'ok' && signed[0] === 'ok',
        JSON.stringify([deployed, added, signed]));
    check('bratislava: the ASiC getter returns the signature', envelope[0] === 'ok' && envelope[1] === SIGNED, JSON.stringify(envelope));
    check('bratislava: the form is signed from its XML into an ASiC-E with embedded schemas',
        request.payloadMimeType === 'application/xml;base64' && request.container === 'ASiC_E'
        && (request.eform || {}).identifier === 'App.DZN/1.0' && (request.eform || {}).embedUsedSchemas === true,
        JSON.stringify(request).slice(0, 240));
}

// The workdesk selects D.Launcher 2 before it calls the BP adapter.
async function socpoistScenarios() {
    const page = newPage(null, 'eformulare.socpoist.sk');
    check('socpoist: D.Bridge 1.5 platform name', page.ditec.AbstractJsCore?.PLATFORM_DLAUNCHER2 === 'dLauncher2');
    if (!haveFixtures('socpoist signer', FIXTURES.socpoist)) return;

    // The portal decodes the schemas before addXmlObject. Browser atob rejects
    // literal XML, whereas Buffer.from(..., 'base64') silently drops characters.
    const sb = page.sandbox;
    sb.atob = atob;
    sb.ditec = page.ditec;
    vm.runInContext('Math.uuid = () => "test";', sb);
    vm.runInContext(fs.readFileSync(FIXTURES.socpoist, 'utf8'), sb, { filename: 'socpoist-signer.js' });
    const xml = '<Test>Žiadosť</Test>';
    const api = { postAsForm: async () => ({ data: { xsd: b64('<schema/>'), xslt: b64('<stylesheet/>') } }) };
    const config = {
        langId: 'sk', resourceUrl: { getXmlDetail: '/test' },
        eformMetadata: { name: 'Test', title: 'Test', identifier: 'Test', version: '1.0', targetNamespace: 'urn:test' },
    };
    let signer;
    sb.addSignerImplementation({ factory(name, deps) {
        signer = deps.at(-1)(null, { debug() {}, error() {} }, sb.window, api, null);
    } });
    for (const outcome of ['signed', 'cancelled']) {
        page.app.outcome = outcome;
        const results = [];
        const before = page.requests.length;
        signer.signXml(config, xml, (value) => results.push(value), (error) => results.push(String(error)),
            () => results.push('cancelled'), () => {}, () => {});
        await settle();
        check(`socpoist: ${outcome} returns once`, results.length === 1 && results[0] === (outcome === 'signed' ? SIGNED : 'cancelled'), results);
        const request = page.requests[before];
        check(`socpoist: ${outcome} requests one ASiC-E with unchanged XML and schema references`,
            page.requests.length === before + 1 && request?.container === 'ASiC_E' && request.content === b64(xml)
            && request.eform?.schema === '<schema/>' && request.eform.transformation === '<stylesheet/>'
            && request.eform.embedUsedSchemas === false && request.eform.schemaIdentifier === 'urn:test/form.xsd');
    }
}

// --- obcan.justice.sk: the signer hook of the eŽaloby portal of 2026-12-28 ---

async function ezalobyScenarios() {
    if (!haveFixtures('ezaloby', FIXTURES.ezaloby)) return;
    const page = newPage(null, 'obcan.justice.sk');
    currentPage = page;
    const sb = page.sandbox;
    // The portal decodes the schemas itself; browser atob rejects the literal XML.
    sb.atob = atob;
    sb.console = { log() {}, error() {} };
    vm.runInContext(fs.readFileSync(FIXTURES.ezaloby, 'utf8'), sb, { filename: 'ezaloby-signer.js' });

    // The few React semantics the hook uses: state survives, a render reads it.
    const state = [];
    let slot = 0;
    const react = { useState: (initial) => {
        const i = slot++;
        if (!(i in state)) state[i] = initial;
        return [state[i], (value) => { state[i] = value; }];
    } };
    const useSigner = sb.signerHook({
        react, translation: () => ({ t: (key) => key }), uuid: () => 'generated-id',
        decode: (value) => Buffer.from(value, 'base64').toString('utf8'),
    });
    const render = () => { slot = 0; return useSigner(); };

    const form = 'http://schemas.gov.sk/form/00166073.RESS_Test.sk/1.30';
    const xml = '<Navrh>Žiadosť o vydanie</Navrh>';
    const podanie = { typ: 'podanie', podanie: {
        id: 7, contentId: 'aa54f8caf-ca8f', nazov: 'Návrh na začatie konania', content: b64(xml),
        xsd: b64('<schema/>'), xsl: b64('<stylesheet/>'), xsdReference: `${form}/form.xsd`, xslReference: `${form}/form.xslt`,
        xdcData: { xdcIdentifier: 'http://data.gov.sk/doc/eform/00166073.RESS_Test.sk/1.30', xdcVersion: '1.30', xslMediaDestinationTypeDescription: 'HTML' },
    } };
    const priloha = (mimeType, content) => ({ typ: 'priloha', priloha: { contentId: 'b1', nazovSuboru: 'priloha', mimeType, content } });
    const pdf = b64('%PDF-1.4 fake');

    async function run(document) {
        const before = page.requests.length;
        state.length = 0;
        render().signDocument(document);
        await settle();
        return { ...render(), requests: page.requests.slice(before) };
    }

    const signedForm = await run(podanie);
    const eform = signedForm.requests[0]?.eform;
    check('ezaloby: a form is signed once and returned', signedForm.signedDocument === SIGNED && signedForm.requests.length === 1
        && signedForm.signedDocumentTyp === 'podanie' && signedForm.signerStatus === 'init', JSON.stringify(signedForm));
    check('ezaloby: the form is sent unchanged under its content id', signedForm.requests[0]?.content === b64(xml)
        && signedForm.requests[0].filename === 'aa54f8caf-ca8f.xml' && signedForm.requests[0].container === 'ASiC_E');
    check('ezaloby: the form keeps the identifiers D.Signer writes', eform?.identifier === podanie.podanie.xdcData.xdcIdentifier
        && eform.objectIdentifier === `${form}/form.xsd` && eform.objectDescription === 'Návrh na začatie konania'
        && eform.schemaIdentifier === `${form}/form.xsd` && eform.transformationIdentifier === `${form}/form.xslt`
        && eform.schema === '<schema/>' && eform.transformation === '<stylesheet/>' && eform.embedUsedSchemas === false, JSON.stringify(eform));

    for (const [mime, content] of [['application/pdf', pdf], ['text/plain', b64('Žltý kôň')], ['image/png', b64('png')]]) {
        const result = await run(priloha(mime, content));
        check(`ezaloby: attachment ${mime} is signed`, result.signedDocument === SIGNED && result.requests.length === 1
            && result.requests[0].payloadMimeType === `${mime};base64` && result.requests[0].content === content, JSON.stringify(result));
    }

    // The portal enables "Podpísať" again only when the status returns to init.
    for (const outcome of ['cancelled', 'Karta sa nenašla.']) {
        for (const document of [podanie, priloha('application/pdf', pdf)]) {
            page.app.outcome = outcome;
            const failed = await run(document);
            check(`ezaloby: ${outcome} ${document.typ} leaves the button usable`, failed.signerStatus === 'init' && failed.signedDocument === null, failed.signerStatus);
            page.app.outcome = 'signed';
            const retried = await run(document);
            check(`ezaloby: ${document.typ} signs on the next attempt`, retried.signedDocument === SIGNED && retried.requests.length === 1);
        }
    }

    // Safari can lose the reply that carries the signature. The page asks for the
    // same job again and never raises a second prompt.
    page.app.lostResults = 1;
    const recovered = await run(priloha('application/pdf', pdf));
    check('ezaloby: a lost result is collected again without a second request', recovered.signedDocument === SIGNED
        && recovered.requests.length === 1 && recovered.signerStatus === 'init', JSON.stringify(recovered));

    // Safari can restart the extension between deploy() and the signature.
    page.app.unavailableAfterFirstStatus = 'Chevron7 nie je dostupný.';
    const lost = await run(podanie);
    check('ezaloby: an app lost after deploy() leaves the button usable', lost.signerStatus === 'init', lost.signerStatus);
    page.app.unavailableAfterFirstStatus = undefined;

    page.app.unavailable = 'Aplikácia Chevron7 nebeží.';
    const unavailable = await run(podanie);
    // The portal renders the value as it is; an Error object blanks the whole page.
    check('ezaloby: a missing app is shown as plain text and nothing is signed', unavailable.signError === page.app.unavailable
        && unavailable.signerStatus === 'init' && unavailable.requests.length === 0, String(unavailable.signError));
    currentPage = null;
}

// --- ditec.js surface the portals rely on ---

async function surfaceScenarios() {
    const page = newPage(null);
    const ditec = page.ditec;
    check('surface: BP media destination constants', ditec.dSigXadesBpJs.XML_MEDIA_DESTINATION_TYPE_DESC_TXT === 'TXT'
        && ditec.dSigXadesBpJs.XML_MEDIA_DESTINATION_TYPE_DESC_HTML === 'HTML'
        && ditec.dSigXadesBpJs.XML_MEDIA_DESTINATION_TYPE_DESC_XHTML === 'XHTML');
    check('surface: BP XDC namespace constants', ditec.dSigXadesBpJs.XML_XDC_NAMESPACE_URI_V1_1 === 'http://data.gov.sk/def/container/xmldatacontainer+xml/1.1');

    const original = ditec.dSigXadesBpJs;
    try { ditec.dSigXadesBpJs = {}; } catch (error) { /* strict mode in a portal script */ }
    try { ditec.dSigXadesJs = {}; } catch (error) { /* same */ }
    check('surface: a portal script cannot replace the adapters', ditec.dSigXadesBpJs === original && typeof ditec.dSigXadesJs.sign === 'function');
    ditec.config.downloadPage = { url: 'https://example.invalid', title: 'D.Signer' };
    check('surface: config.js may still write its settings', ditec.config.downloadPage.url === 'https://example.invalid');

    for (const [adapter, method, args] of [
        ['dSigXadesBpJs', 'setRevocationChecking', [true, false, 'SHA256']],
        ['dSigXadesBpJs', 'disableMobileSigning', []],
        ['dSigXadesBpJs', 'deployCancel', []],
        ['dSigXadesJs', 'deployCancel', []],
    ]) {
        const result = await new Promise((resolve) => {
            const fn = ditec[adapter][method];
            if (typeof fn !== 'function') return resolve('missing');
            fn.apply(ditec[adapter], [...args, { onSuccess: () => resolve('success'), onError: () => resolve('error') }]);
            setTimeout(() => resolve('no callback'), 200);
        });
        check(`surface: ${adapter}.${method} completes`, result === 'success', result);
    }

    for (const [adapter, method] of [
        ['dSigXadesBpJs', 'getSignatureAndTimeStampWithASiCEnvelopeBase64'],
        ['dSigXadesBpJs', 'loadConfiguration'],
        ['dSigXadesJs', 'getSignedXmlWithEnvelopeGZipBase64'],
        ['dSigXadesJs', 'loadConfiguration'],
    ]) {
        const result = await new Promise((resolve) => {
            const fn = ditec[adapter][method];
            if (typeof fn !== 'function') return resolve('missing');
            const callback = { onSuccess: () => resolve('success'), onError: (e) => resolve(e && e.name === 'DitecError' && e.code === -200 ? 'ditec-error' : `plain ${e}`) };
            fn.apply(ditec[adapter], method === 'loadConfiguration' ? ['', callback] : [callback]);
            setTimeout(() => resolve('no callback'), 200);
        });
        check(`surface: unsupported ${adapter}.${method} fails with a DitecError`, result === 'ditec-error', result);
    }
}

try {
    await portalScenarios('schranka', FIXTURES.schranka);
    await portalScenarios('nove', FIXTURES.nove);
    await noveComposerScenarios(FIXTURES.nove);
    await pfsScenario();
    await rpvsScenarios();
    await kosiceScenarios();
    await bratislavaScenarios();
    await socpoistScenarios();
    await ezalobyScenarios();
    await surfaceScenarios();
} catch (error) {
    // Fixture errors must not be mistaken for an expected portal callback.
    failures += 1;
    console.error(error);
} finally {
    currentPage = null;
}

if (skipped) {
    console.log(`\nportal contract: partial (${skipped} fixture groups skipped)`);
    if (requireFixtures) failures += skipped;
}
if (failures > 0) {
    console.log(`\n${failures} check(s) failed`);
    process.exitCode = 1;
} else if (!skipped) {
    console.log('\nportal contract: all green');
}
