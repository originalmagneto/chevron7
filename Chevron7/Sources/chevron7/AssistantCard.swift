import Foundation
import MCP
import Chevron7Integration

enum AssistantCard {
    static let uri = "ui://chevron7/document-v3.html"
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
    *{box-sizing:border-box}
    body{margin:0;font:13px/1.4 system-ui;color-scheme:light dark;--ink:#17191e;--sub:#555963;--line:#d6d7da;--bg:#fff;--ok:#007650;--warn:#965000;color:var(--ink);container-type:inline-size}
    @media(prefers-color-scheme:dark){body{--ink:#f2f2f2;--sub:#b2b5ba;--line:#424346;--bg:#242527;--ok:#70dcb0;--warn:#ffc275}}
    article{display:flex;align-items:center;gap:8px;flex-wrap:wrap;border:1px solid var(--line);border-radius:12px;background:var(--bg);padding:12px;width:100%;max-width:480px;overflow-wrap:anywhere}
    main{flex:1 1 190px;min-width:0}h2{font-size:14px;font-weight:600;margin:0 0 3px}
    div,nav{display:flex;align-items:center;flex-wrap:wrap;gap:4px 7px;min-width:0}
    p,section,details{margin:0;font-size:12px;color:var(--sub);min-width:0}
    p+p:before{content:'· ';color:var(--sub)}b{font-weight:550}b.ok{color:var(--ok)}b.warn{color:var(--warn)}
    section,details{flex-basis:100%;white-space:pre-line}details section{margin-top:7px}summary{cursor:pointer}
    button,select{font:550 12px system-ui;color:inherit;border:1px solid var(--line);border-radius:8px;min-height:29px;padding:4px 10px;background:var(--bg);cursor:pointer;max-width:100%}
    button:first-of-type{background:var(--ink);color:var(--bg);border-color:transparent}
    button:hover,select:hover{border-color:var(--sub)}button:disabled,select:disabled{opacity:.55;cursor:wait}
    label{display:grid;gap:3px;font-size:12px;max-width:100%}nav:has(select){flex-basis:100%;align-items:end}
    button.settings{padding:4px 7px}svg{display:block}section:empty,nav:empty{display:none}
    @container(max-width:440px){nav{flex-basis:100%}}
    </style>
    <article aria-live="polite"><main><h2>Čakám na výsledok…</h2><div></div></main></article>
    <template><svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" aria-hidden="true"><path d="M3 7h4m4 0h10M3 17h10m4 0h4M7 5h4v4H7zM13 15h4v4h-4z"/></svg></template>
    <script>
    const box=document.querySelector('div'), title=document.querySelector('h2')
    const add=(parent,tag,text)=>{const el=document.createElement(tag);el.textContent=text;parent.append(el);return el}
    const row=(key,value,good=false)=>{const p=add(box,'p',key?key+' ':'');add(p,'b',value).className=good?'ok':''}
    const states={valid:'Platný',invalid:'Neplatný',unsigned:'Bez podpisu',indeterminate:'Neurčená platnosť',notValidated:'Neoverené'}
    const jobs={awaitingConfirmation:'Potvrď v Chevron7',signing:'Podpisuje sa',cancelled:'Zrušené',failed:'Chyba',outcomeUnknown:'Neistý výsledok. Neopakuj podpis.'}
    function render(data){
      box.replaceChildren()
      const job=data?.result||{}, result=job.result||job, check=result.verification||result
      title.textContent=result.output?.path?.split('/').pop()||result.input?.name||result.inputs?.[0]?.name||(typeof file==='string'&&base(file))||'Dokument'
      if(!data?.ok){row('Stav',data?.error?.message||'Výsledok nie je dostupný');return}
      if(job.state&&job.state!=='completed'){row('Stav',jobs[job.state]||'Skontroluj výsledok v Chevron7');return}
      if(result.matches2b!==undefined){
        const status=add(add(box,'p',''),'b',result.matches2b?'✓ PDF/A-2b vyhovuje':'⚠ Nevyhovuje PDF/A-2b')
        status.className=result.matches2b?'ok':'warn'
        const n=result.pages
        if(Number.isInteger(n))add(box,'p',n+(n===1?' strana':n>=2&&n<=4?' strany':' strán'))
        if(result.output&&result.unchanged)add(box,'p','Bez zmeny')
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
    const actions=add(document.querySelector('article'),'nav','')
    const note=add(document.querySelector('article'),'section','')
    note.setAttribute('role','status')
    let ready=false, enabled=false, file='', pending=null, serial=1, initial=true
    const base=path=>path.split('/').pop()
    function button(label,run){
      const b=add(actions,'button',label)
      b.onclick=()=>{if(!pending&&b.isConnected)run()}
      return b
    }
    const destination=format=>file.slice(0,-4)+'-podpisane.'+(format==='pades'?'pdf':'asice')
    function sign(format='pades',level='T'){
      call('sign',{file,output:destination(format),format,level,requestKey:crypto.randomUUID()})
    }
    function prepare(){
      actions.replaceChildren()
      const choose=(title,values)=>{
        const label=add(actions,'label',title)
        const select=add(label,'select','')
        for(const [key,text] of values)add(select,'option',text).value=key
        return select
      }
      const format=choose('Formát',[['pades','PAdES'],['asice','ASiC-E']])
      const level=choose('Časová pečiatka',[['T','S pečiatkou'],['B','Bez pečiatky']])
      const output=()=>destination(format.value)
      format.onchange=()=>{note.textContent='Výstup '+base(output())+'. Podpis potvrďte osobne v Chevron7.'}
      format.onchange()
      button('Podpísať',()=>sign(format.value,level.value))
      button('Späť',()=>show(current))
    }
    let current, refresh, polls=0
    function show(reply,watch=true){
      clearTimeout(refresh)
      current=reply
      actions.replaceChildren()
      note.textContent=''
      const data=reply?.structuredContent, r=data?.result
      render(data)
      if(!enabled||!data?.ok||!r)return
      const writable=reply._meta?.['chevron7/writable']===true
      if(r.state){
        if(r.jobId&&['awaitingConfirmation','signing'].includes(r.state)){
          const args={jobId:r.jobId}
          button('Obnoviť stav',()=>{polls=0;call('job_get',args)})
          if(watch&&polls<60)refresh=setTimeout(()=>{
            if(pending||reply!==current||document.hidden)return
            polls++
            call('job_get',args)
          },polls<5?3000:10000)
          if(writable&&r.state==='awaitingConfirmation')button('Zrušiť žiadosť',()=>call('job_cancel',args))
        }
        if(r.error?.code==='OUTPUT_DELIVERY_FAILED')note.textContent='Podpis už vznikol. Použite uloženie výsledku úlohy, nepodpisujte znova.'
        return
      }
      if(r.output?.path)file=r.output.path
      if(typeof file!=='string'||!file.startsWith('/')||base(file)!==(r.output?base(r.output.path):r.input?.name))return
      const pdf=/\.pdf$/i.test(file)
      if(pdf&&r.matches2b===undefined)button('Skontrolovať PDF/A',()=>call('pdfa_check',{file}))
      if(pdf&&writable&&r.matches2b===false&&r.canRewrite===true)
        button('Konvertovať',()=>call('pdfa_convert',{file,output:file.slice(0,-4)+'-PDFA.pdf'}))
      if(r.validationPerformed!==true&&r.signed!==false&&r.signatureCount!==0){
        button('Overiť podpisy',()=>call('validate',{file}))
        note.textContent='Overenie môže kontaktovať služby dôvery a odvolania certifikátov.'
      }
      if(pdf&&writable&&!r.encrypted&&r.validationState!=='invalid'&&crypto.randomUUID){
        const quick=button('Podpísať',()=>sign())
        quick.title='PAdES s časovou pečiatkou · Potvrdenie v Chevron7'
        quick.setAttribute('aria-description',quick.title)
        const options=button('',prepare)
        options.className='settings'
        options.title='Nastavenia podpisu'
        options.setAttribute('aria-label',options.title)
        options.append(document.querySelector('template').content.cloneNode(true))
      }
    }
    function failure(name){
      if(['sign','pdfa_convert','job_cancel'].includes(name)){
        actions.replaceChildren()
        note.textContent='Výsledok nie je potvrdený. Skontrolujte Chevron7 a výstupný priečinok. Žiadosť neopakujte.'
      }else{
        show(current,false)
        note.textContent='Kontrola sa nepodarila. Skontrolujte pripojenie k Chevron7.'
      }
    }
    function call(name,args){
      if(pending||!enabled)return
      clearTimeout(refresh)
      const id=++serial
      for(const field of actions.querySelectorAll('button,select'))field.disabled=true
      if(name!=='job_get')note.textContent=name==='sign'?'Potvrďte podpis v Chevron7.':'Čakám na Chevron7…'
      const timer=setTimeout(()=>{if(pending?.id===id){pending=null;failure(name)}},120000)
      pending={id,name,timer}
      send({id,method:'tools/call',params:{name:'chevron7_'+name,arguments:args}})
    }
    document.addEventListener('visibilitychange',()=>{
      if(!document.hidden&&!pending&&current&&polls<60&&['awaitingConfirmation','signing'].includes(current.structuredContent?.result?.state))show(current)
    })
    addEventListener('message',e=>{
      const msg=e.data
      if(e.source!==parent||msg?.jsonrpc!=='2.0')return
      if(msg.id===1&&msg.result&&!ready){
        ready=true
        enabled=!!msg.result.hostCapabilities?.serverTools
        send({method:'ui/notifications/initialized',params:{}})
        new ResizeObserver(()=>send({method:'ui/notifications/size-changed',params:{height:Math.ceil(document.body.getBoundingClientRect().height)}})).observe(document.body)
      }
      if(!ready)return
      if(initial&&msg.method==='ui/notifications/tool-input')file=msg.params?.arguments?.file||''
      if(initial&&msg.method==='ui/notifications/tool-result'){initial=false;show(msg.params)}
      if(pending&&msg.id===pending.id&&!msg.method){
        const {name,timer}=pending
        clearTimeout(timer)
        pending=null
        if(msg.error||!msg.result?.structuredContent)failure(name)
        else show(msg.result)
      }
    })
    send({id:1,method:'ui/initialize',params:{protocolVersion:'2026-01-26',appInfo:{name:'Chevron7',version:'\#(safeVersion)'},appCapabilities:{}}})
    </script></html>
    """#
    }
}
