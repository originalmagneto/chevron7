import Foundation
import MCP
import Chevron7Integration

enum AssistantCard {
    static let uri = "ui://chevron7/document-v1.html"
    static let mime = "text/html;profile=mcp-app"
    static let resources = [Resource(name: "Chevron7", uri: uri, mimeType: mime)]
    static func htmlForResource(_ requested: String) -> String? {
        resources.contains(where: { $0.uri == requested }) ? html : nil
    }
    static let metadata: Metadata = ["ui": .object(["resourceUri": .string(uri)])]
    static let html = page(version: Chevron7CLI.version)

    static func page(version: String) -> String {
        let safeVersion = version.wholeMatch(of: /^[0-9]+[.][0-9]+[.][0-9]+$/) == nil ? "development" : version
        return #"""
    <!doctype html><html lang="sk"><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
    <meta http-equiv="Content-Security-Policy" content="default-src 'none'; script-src 'unsafe-inline'; style-src 'unsafe-inline'">
    <style>
    *{box-sizing:border-box}body{margin:0;font:14px/1.45 system-ui;color:#162338;--dim:#55657a;--line:#14284a24;--green:#006848;--accent:#17589a;--bg:#f4f7fc}
    article{border:1px solid var(--line);border-radius:16px;background:var(--bg);padding:14px 17px;max-width:480px;overflow-wrap:anywhere}
    header{font-size:12px;font-weight:650;color:var(--dim)}svg{vertical-align:middle;margin-right:6px}h2{font-size:17px;margin:9px 0}
    p{display:flex;justify-content:space-between;gap:14px;margin:6px 0}b{text-align:right;font-size:13px}b.ok{color:var(--green)}
    details{border-top:1px solid var(--line);padding-top:10px;margin-top:12px}summary{cursor:pointer;color:var(--accent)}
    section{margin-top:8px;font-size:13px;color:var(--dim);white-space:pre-line}
    @media(prefers-color-scheme:dark){body{color:#f5f7fc;--dim:#bdc9dc;--line:#ffffff22;--green:#78e1b5;--accent:#a6caff;--bg:#172237}}
    </style>
    <article aria-live="polite"><header><svg width="20" height="20" viewBox="0 0 20 20" aria-hidden="true"><rect width="20" height="20" rx="6" fill="#122849"/><path d="M5 13L10 7L15 13" fill="none" stroke="#ffd28a" stroke-width="2.4" stroke-linecap="round"/></svg>Chevron7</header><h2>Čakám na výsledok…</h2><div></div></article>
    <script>
    const box=document.querySelector('div'), title=document.querySelector('h2')
    const add=(parent,tag,text)=>{const el=document.createElement(tag);el.textContent=text;parent.append(el);return el}
    const row=(key,value,good=false)=>{const p=add(box,'p',key);add(p,'b',value).className=good?'ok':''}
    const states={valid:'Platný',invalid:'Neplatný',unsigned:'Bez podpisu',indeterminate:'Neurčená platnosť',notValidated:'Neoverené'}
    const jobs={awaitingConfirmation:'Potvrď v Chevron7',signing:'Podpisuje sa',cancelled:'Zrušené',failed:'Chyba',outcomeUnknown:'Neistý výsledok. Neopakuj podpis.'}
    function render(data){
      box.replaceChildren()
      const job=data?.result||{}, result=job.result||job, check=result.verification||result
      title.textContent=result.output?.path?.split('/').pop()||result.input?.name||result.inputs?.[0]?.name||'Dokument'
      if(!data?.ok){row('Stav',data?.error?.message||'Výsledok nie je dostupný');return}
      if(job.state&&job.state!=='completed'){row('Stav',jobs[job.state]||'Skontroluj výsledok v Chevron7');return}
      if(result.matches2b!==undefined){
        row('PDF/A-2b',result.matches2b?'Vyhovuje':'Nevyhovuje',result.matches2b)
        row('Strany',result.pages)
        if(result.output)row('Kópia',result.unchanged?'Bez zmeny':'Prevedená')
        for(const [key,text] of [['signed','Podpis'],['form','Formulár'],['hasEmbeddedFiles','Vložené prílohy'],['encrypted','Šifrovanie']])if(result[key])row(text,'Prítomné')
        return
      }
      if(result.signed)row('Súbor','Uložený',true)
      const valid=check.validationPerformed===true&&check.validationState==='valid'&&check.unverifiedDocumentCount===0&&check.signatureCount>0
      row('Podpisy'+(Number.isInteger(check.signatureCount)?' · '+check.signatureCount:''),valid?'Platné':check.validationState==='valid'?'Neúplná kontrola':states[check.validationState]||'Neoverené',valid)
      function list(tree){return [...(tree?.signatures||[]),...(tree?.documents||[]).flatMap(d=>list(d.nested))]}
      const signatures=list(check.tree)
      if(!signatures.length)return
      row('S pečiatkou podpisu',signatures.filter(s=>s.hasTimestamp).length+' z '+signatures.length)
      const detail=add(box,'details','');add(detail,'summary','Podrobnosti podpisov')
      for(const s of signatures)add(detail,'section',[s.signerDisplayName,s.format,states[s.state]||'Neoverené',s.signingTime&&'Čas podpisu · '+s.signingTime,s.hasTimestamp&&'Pečiatka podpisu · '+[s.signatureTimestamp?.authority,s.signatureTimestamp?.time].filter(Boolean).join(' · '),s.dataTimestamp&&'Pečiatka údajov · '+[s.dataTimestamp.authority,s.dataTimestamp.time].filter(Boolean).join(' · ')].filter(Boolean).join('\n'))
    }
    const send=params=>parent.postMessage({jsonrpc:'2.0',...params},'*')
    let ready=false
    addEventListener('message',e=>{
      if(e.source!==parent||e.data?.jsonrpc!=='2.0')return
      if(e.data.id===1&&e.data.result&&!ready){ready=true;send({method:'ui/notifications/initialized',params:{}})
        new ResizeObserver(()=>send({method:'ui/notifications/size-changed',params:{height:document.body.scrollHeight}})).observe(document.body)}
      if(e.data.method==='ui/notifications/tool-result')render(e.data.params?.structuredContent)
    })
    send({id:1,method:'ui/initialize',params:{protocolVersion:'2026-01-26',appInfo:{name:'Chevron7',version:'\#(safeVersion)'},appCapabilities:{}}})
    </script></html>
    """#
    }
}
