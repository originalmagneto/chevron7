import Foundation
import MCP
import Chevron7Integration

enum AssistantCard {
    static let uri = "ui://chevron7/document-v4.html"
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
    .proof{--tone:var(--warn);padding:10px 12px;gap:6px;border-color:color-mix(in srgb,var(--tone) 28%,var(--line));background:linear-gradient(100deg,color-mix(in srgb,var(--tone) 10%,var(--bg)),var(--bg) 75%);font-variant-numeric:tabular-nums}
    .proof.good{--tone:var(--ok)}.proof.bad{--tone:light-dark(#af2828,#ff9898)}
    .proof main{flex-basis:100%}.proof h2{display:none}.proof #report{display:grid;gap:7px}
    .signer{display:grid;grid-template-columns:38px minmax(0,1fr) auto;gap:7px;align-items:center}
    .signer+.signer,footer{border-top:1px solid var(--line);padding-top:6px}
    .signer svg{color:var(--tone)}.who{display:block;font-weight:600;font-size:14px}
    .who small{font-weight:400;font-size:12px;color:var(--sub)}
    .who p{font-weight:400;margin-top:3px}.badgeIcon{color:var(--tone);font-size:20px;text-align:center}.badge{color:var(--tone);font-size:12px;border-radius:6px;padding:3px 7px;background:color-mix(in srgb,var(--tone) 10%,transparent)}
    .facts{display:grid;grid-column:2/-1;gap:3px;color:var(--sub);font-size:12px}
    .facts div{justify-content:space-between}.facts b{color:var(--ink);font-weight:500;max-width:100%}
    footer{display:none}.proof footer{display:flex;align-items:center;gap:6px;flex-basis:100%;font-size:12px;color:var(--sub)}
    footer span{flex:1;min-width:0}footer button,footer button:first-of-type{background:transparent;color:var(--tone);border-color:transparent;padding:2px 5px;min-height:26px}
    footer button:hover{border-color:var(--line)}.proof nav{flex-basis:100%}
    .proof:not(.expanded) .facts,.proof:not(.menu) nav,.proof:not(.menu) .disclosure,article:not(:has(nav button)) #more{display:none}
    @container(max-width:390px){.signer{grid-template-columns:28px minmax(0,1fr);gap:4px 8px}.signer svg{width:28px}.badge{grid-column:2;justify-self:start}.facts{grid-column:1/-1}}
    </style>
    <article aria-live="polite"><main><h2>Čakám na výsledok…</h2><div id="report"></div></main>
    <footer><svg width="15" height="15" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" aria-hidden="true"><path d="M5 2h9l5 5v15H5z M14 2v6h5 M9 13h6 M9 17h4"/></svg><span id="filename"></span><button id="detail" aria-controls="report">Detail ⌄</button><button id="more" aria-controls="actions" aria-label="Ďalšie akcie">•••</button></footer></article>
    <template><svg width="16" height="16" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.7" stroke-linecap="round" aria-hidden="true"><path d="M3 7h4m4 0h10M3 17h10m4 0h4M7 5h4v4H7zM13 15h4v4h-4z"/></svg></template>
    <template id="seal"><svg width="36" height="36" viewBox="0 0 24 24" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linejoin="round" stroke-linecap="round" aria-hidden="true"><path d="M12 2l3 2 4 .3.7 3.8 2.3 3.3-2.3 3.3-.7 3.8-4 .3-3 2-3-2-4-.3-.7-3.8L2 11.4l2.3-3.3L5 4.3 9 4z M8 11l3 3 5-5"/></svg></template>
    <script>
    const box=document.querySelector('div'), title=document.querySelector('h2')
    const add=(parent,tag,text)=>{const el=document.createElement(tag);el.textContent=text;parent.append(el);return el}
    const row=(key,value,good=false)=>{const p=add(box,'p',key?key+' ':'');add(p,'b',value).className=good?'ok':''}
    const states={valid:'Platný',invalid:'Neplatný',unsigned:'Bez podpisu',indeterminate:'Neurčená platnosť',notValidated:'Neoverené'}
    const jobs={awaitingConfirmation:'Potvrď v Chevron7',signing:'Podpisuje sa',cancelled:'Zrušené',failed:'Chyba',outcomeUnknown:'Neistý výsledok. Neopakuj podpis.'}
    const card=document.querySelector('article'), detail=document.querySelector('#detail'), more=document.querySelector('#more')
    function toggle(control,style,on){
      card.classList.toggle(style,on)
      control.setAttribute('aria-expanded',String(on))
      if(control===detail)detail.textContent=on?'Zbaliť ⌃':'Detail ⌄'
    }
    detail.onclick=()=>toggle(detail,'expanded',!card.classList.contains('expanded'))
    more.onclick=()=>toggle(more,'menu',!card.classList.contains('menu'))
    document.addEventListener('keydown',e=>{
      if(e.key==='Escape'&&card.classList.contains('menu')&&!pending){
        if(actions.querySelector('select'))show(current)
        toggle(more,'menu',false)
        more.focus()
      }
    })
    function utc(value){
      if(!value)return ''
      const m=/^(\d{4})-(\d{2})-(\d{2})T(\d\d:\d\d:\d\d)(?:\.\d+)?Z$/.exec(value)
      return m?Number(m[3])+'. '+Number(m[2])+'. '+m[1]+' · '+m[4]+' UTC':value
    }
    function signer(s,source,verified,complete){
      const item=add(box,'div','')
      item.className='signer'
      const state=verified?s.state:'notValidated'
      if(complete)item.append(document.querySelector('#seal').content.cloneNode(true))
      else add(item,'b',state==='invalid'?'✕':'ⓘ').className='badgeIcon'
      const who=add(item,'div','')
      who.className='who'
      const [name,role]=(s.signerDisplayName||'Neznámy podpisovateľ').split(/ (?=OPRÁVNENIE )/,2)
      add(who,'span',name)
      if(role)add(who,'small',' '+role)
      const format=s.format?.replace('_BASELINE_','-')
      add(who,'p',[format,s.hasTimestamp?'◷ S pečiatkou':'Bez pečiatky'].filter(Boolean).join(' · ')).title=s.format||''
      const label=state==='valid'?'Platný podpis':state==='invalid'?'Neplatný podpis':states[state]||'Neoverené'
      add(item,'b',label).className='badge'
      const facts=add(item,'div','')
      facts.className='facts'
      const fact=(key,value)=>{if(value)add(add(facts,'div',key),'b',value)}
      fact('Vložený dokument',source)
      fact('Čas podpisu',utc(s.signingTime))
      if(s.hasTimestamp){
        fact('Časová pečiatka',utc(s.signatureTimestamp?.time))
        fact('Autorita',s.signatureTimestamp?.authority)
      }
      fact('Pečiatka údajov',utc(s.dataTimestamp?.time))
      fact('Autorita údajov',s.dataTimestamp?.authority)
      if(!facts.children.length)fact('Formát',s.format||'Neuvedený')
    }
    function render(data){
      card.className=''
      toggle(detail,'expanded',false)
      toggle(more,'menu',false)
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
      const verified=check.validationPerformed===true&&!check.validationError
      const valid=verified&&check.validationState==='valid'&&check.unverifiedDocumentCount===0&&check.signatureCount>0
      function list(tree,source){
        return [...(tree?.signatures||[]).map(s=>({s,source})),...(tree?.documents||[]).flatMap(d=>list(d.nested,d.name))]
      }
      const signatures=list(check.tree)
      if(!signatures.length){
        if(result.signed)row('Súbor','Uložený',true)
        row('Podpisy',valid?'Platné':check.validationState==='valid'?'Neúplná kontrola':states[check.validationState]||'Neoverené',valid)
        return
      }
      const complete=valid&&signatures.length===check.signatureCount&&signatures.every(({s})=>s.state==='valid')
      const invalid=check.validationState==='invalid'||signatures.some(({s})=>s.state==='invalid')
      card.className=complete?'proof good':invalid?'proof bad':'proof'
      document.querySelector('#filename').textContent=(result.signed?'Uložené · ':'')+title.textContent
      if(!complete&&check.validationState!=='notValidated')row('Kontrola',invalid?'Neplatný podpis':check.validationError?'Overenie zlyhalo':'Neúplné overenie')
      for(const {s,source} of signatures)signer(s,source,verified,complete)
    }
    const send=params=>parent.postMessage({jsonrpc:'2.0',...params},'*')
    const actions=add(document.querySelector('article'),'nav','')
    actions.id='actions'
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
      note.className=''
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
        note.className='disclosure'
        note.textContent='Overenie môže kontaktovať služby dôvery a odvolania certifikátov.'
      }
      if(pdf&&writable&&!r.encrypted&&r.validationState!=='invalid'&&crypto.randomUUID){
        const quick=button(card.classList.contains('proof')?'Pridať podpis':'Podpísať',()=>sign())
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
      note.className=''
      if(['sign','pdfa_convert','job_cancel'].includes(name)){
        actions.replaceChildren()
        note.textContent='Výsledok nie je potvrdený. Skontrolujte Chevron7 a výstupný priečinok. Žiadosť neopakujte.'
      }else{
        show(current,false)
        note.className=''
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
