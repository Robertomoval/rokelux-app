(() => {
  let preview=null, requestId=null, busy=false;
  const el=id=>document.getElementById(id);
  const node=(tag,text)=>{const n=document.createElement(tag);n.textContent=text;return n;};
  const master=()=>typeof canEditMasterCertificate==='function'&&canEditMasterCertificate();
  async function rpc(name,args={}) {
    const {data,error}=await sb.rpc('rokelux_campaign_'+name,args);
    if(error)throw Error(error.message);
    return data;
  }
  function sync(){const link=el('campaignLink');if(link){link.hidden=!master();link.style.display=master()?'':'none';}}
  const originalApply=applyRole;
  applyRole=function(){const result=originalApply.apply(this,arguments);sync();return result;};
  const originalGo=go;
  go=function(id){if(id==='clientCampaigns'&&!master())return;const result=originalGo.apply(this,arguments);if(id==='clientCampaigns')historyLoad();return result;};
  const status=t=>el('campaignStatus').textContent=t;
  function invalidate(){preview=null;requestId=null;el('campaignSend').disabled=true;el('campaignRecipients').replaceChildren();el('campaignCount').textContent='';}
  async function showPreview(){
    if(!master()||busy)return;
    busy=true;invalidate();status('Consultando clientes…');
    try{
      const data=await rpc('preview');
      preview=data.targets;requestId=crypto.randomUUID();
      el('campaignCount').textContent=preview.length+' correos únicos válidos de '+data.active_count+' clientes activos. '+(data.active_count-preview.length)+' sin correo válido o duplicados.';
      for(const t of preview)el('campaignRecipients').append(node('li',t.name+' · '+t.email));
      el('campaignSend').disabled=!preview.length;
      status('Revisa los destinatarios antes de enviar.');
    }catch(e){status('No se pudo consultar: '+e.message);}finally{busy=false;}
  }
  async function send(){
    if(!master()||busy||!preview||!requestId)return;
    const subject=el('campaignSubject').value.trim(),body=el('campaignBody').value.trim();
    if(!subject||!body){status('Completa el asunto y el mensaje.');return;}
    if(!confirm('¿Enviar este mensaje a '+preview.length+' destinatarios? Cada cliente recibirá un correo individual.'))return;
    busy=true;el('campaignSend').disabled=true;status('Registrando el envío…');
    try{
      await rpc('create',{p_id:requestId,p_subject:subject,p_body:body,p_expected:preview});
      invalidate();el('campaignSubject').value='';el('campaignBody').value='';
      status('Envío registrado. Se procesará automáticamente. Consulta el historial para ver el resultado.');
      await historyLoad();
    }catch(e){status('No se pudo confirmar el envío: '+e.message+' Consulta el historial antes de repetir.');el('campaignSend').disabled=!preview;}
    finally{busy=false;}
  }
  async function historyLoad(){
    if(!master())return;
    const list=el('campaignHistory');list.replaceChildren(node('p','Consultando historial…'));
    try{
      const rows=await rpc('history');list.replaceChildren();
      if(!rows.length)list.append(node('p','Todavía no hay envíos.'));
      for(const r of rows){
        const line=node('div','');line.className='panel';line.style.marginTop='8px';
        line.append(node('b',r.subject),node('p',new Date(r.created_at).toLocaleString('es-EC')+' · '+r.sent+'/'+r.total+' aceptados por el correo · '+r.pending+' pendientes · '+r.attention+' requieren revisión'));
        list.append(line);
      }
    }catch(e){list.replaceChildren(node('p','No se pudo consultar el historial.')); }
  }
  document.addEventListener('DOMContentLoaded',()=>{
    const settings=el('settings');if(!settings)return;
    const link=document.createElement('button');link.id='campaignLink';link.className='btn ghost';link.hidden=true;
    link.style.marginTop='14px';link.textContent='Correos a clientes';link.onclick=()=>go('clientCampaigns');
    settings.append(link);
    const section=document.createElement('section');section.id='clientCampaigns';section.className='screen';
    section.innerHTML='<div class="section-title"><h2>Correos a clientes</h2><span class="muted">Administrador master</span></div><div class="panel"><p>Redacta un mensaje para todos los clientes activos con correo registrado. Cada cliente recibe su propio correo.</p><label>Asunto<input id="campaignSubject" maxlength="180" placeholder="Ej. Saludo de Navidad"></label><label>Mensaje<textarea id="campaignBody" rows="10" maxlength="20000" placeholder="Escribe aquí tu mensaje"></textarea></label><div class="actions"><button class="btn ghost" id="campaignPreview">Revisar destinatarios</button><button class="btn" id="campaignSend" disabled>Enviar a todos</button></div><p id="campaignStatus" role="status"></p><p id="campaignCount"></p><details><summary>Destinatarios</summary><ul id="campaignRecipients"></ul></details></div><div class="panel" style="margin-top:16px"><h3>Historial de envíos</h3><button class="btn ghost" id="campaignRefresh">Actualizar estado</button><div id="campaignHistory"></div></div><button class="btn ghost" id="campaignBack">Volver a configuración</button>';
    settings.after(section);
    el('campaignPreview').onclick=showPreview;el('campaignSend').onclick=send;el('campaignRefresh').onclick=historyLoad;el('campaignBack').onclick=()=>go('settings');sync();
  });
})();
