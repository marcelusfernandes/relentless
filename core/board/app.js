import {durationText, stageTotals, stageVisits} from './stage_time.mjs';
import {markdown} from './markdown.mjs';
const $ = (q, root=document) => root.querySelector(q);
const $$ = (q, root=document) => Array.from(root.querySelectorAll(q));
const repos = $('meta[name=board-repo]').content.split(',').filter(Boolean);
const decisionRepo = $('meta[name=cloud-decisions]').content;
const localRepo = $('meta[name=local-repo]').content;
const localLogin = $('meta[name=local-login]').content;
const selectionKey='relentless:board:repository';
const selected=localStorage.getItem(selectionKey);
let repo=repos.includes(selected)?selected:repos[0];
const token = $('meta[name=board-token]').content;
const paths = {
  board: 'M3 4h18v16H3z M9 4v16 M15 4v16',
  decision:'M12 3 3 12l9 9 9-9z M12 15v-4 M12 8h.01',
  warning:'M12 3 2.5 21h19L12 3z M12 9v5 M12 17.5h.01',
  star:'m12 3 2.9 5.8 6.5 1-4.7 4.6 1.1 6.4-5.8-3-5.8 3 1.1-6.4-4.7-4.6 6.5-1z',
  activity:'M2 12h5l3-8 4 16 3-8h5',
  sidebar:'M5 4h14q2 0 2 2v12q0 2-2 2H5q-2 0-2-2V6q0-2 2-2z M9 4v16',
  folder:'M3 6q0-2 2-2h5l2 3h7q2 0 2 2v9q0 2-2 2H5q-2 0-2-2z',
  search:'M17.5 10.5a7 7 0 1 1-14 0 7 7 0 1 1 14 0z M16 16l5 5',
  filter:'M3 8h5m4 0h9 M3 16h10m4 0h4 M12 8a2 2 0 1 1-4 0 2 2 0 1 1 4 0 M17 16a2 2 0 1 1-4 0 2 2 0 1 1 4 0',
  plus:'M5 12h14 M12 5v14', close:'m6 6 12 12 M18 6 6 18', chevron:'m9 6 6 6-6 6',
  arrow:'M4 12h16m-6-6 6 6-6 6',
  flask:'M9 3h6 M10 3v7l-6 9q-1 2 2 2h12q3 0 2-2l-6-9V3 M8 14h8',
  github:'M9 21v-3.5c0-1 .3-1.6.8-2C6 15 3.5 14 3.5 9.7c0-1.3.5-2.4 1.3-3.2C4.5 5.6 4.5 4.3 5 3c1.6-.1 2.6.5 3.7 1.3a12 12 0 0 1 6.6 0C16.4 3.5 17.4 2.9 19 3c.5 1.3.5 2.6.2 3.5.8.8 1.3 1.9 1.3 3.2 0 4.3-2.5 5.3-6.3 5.8.5.4.8 1 .8 2V21 M9 19c-5 1-4-2-6-3',
  refresh:'M4 10a8 8 0 0 1 13.6-3.6L20 9 M20 4v5h-5 M20 14a8 8 0 0 1-13.6 3.6L4 15 M4 20v-5h5',
  play:'M7 4v16l13-8z', pause:'M7 5h3v14H7z M14 5h3v14h-3z',
  reset:'M4 4v6h6 M4 10a8 8 0 1 1 1 6', check:'m5 12 4.5 4.5L19 7',
  comment:'M21 11.5a8.8 8.8 0 0 1-9 8.5 10 10 0 0 1-4-.8L3 21l1.5-5A8 8 0 0 1 3 11.5a9 8.5 0 0 1 18 0z',
  edit:'m4 16 12-12a2.85 2.85 0 0 1 4 4L8 20l-5 1z M14 6l4 4',
  pr:'M8 5a2 2 0 1 1-4 0 2 2 0 1 1 4 0 M8 19a2 2 0 1 1-4 0 2 2 0 1 1 4 0 M20 19a2 2 0 1 1-4 0 2 2 0 1 1 4 0 M6 7v10 M18 17V8q0-3-3-3h-3 M15 2l-3 3 3 3',
  enhancement:'M12 3q1 8 9 9-8 1-9 9-1-8-9-9 8-1 9-9z M19 3v4m-2-2h4',
  bug:'M6 12a6 6 0 0 1 12 0v3a6 6 0 0 1-12 0z M6 12h12m-6 0v8M8 7 6 4m10 3 2-3 M6 10 3 8m3 6H2m4 3-3 2m15-9 3-2m-3 6h4m-4 3 3 2',
  documentation:'M5 3h9l5 5v13H5z M14 3v6h5M9 13h6m-6 4h5',
  epic:'M13 2 4 14h7l-1 8 10-13h-8z',
  issue:'M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0z M12 12h.01',
  bot:'M5 8h14q2 0 2 2v8q0 2-2 2H5q-2 0-2-2v-8q0-2 2-2z M12 8V4m-1 0h2 M8 13v2m8-2v2',
  person:'M16 8a4 4 0 1 1-8 0 4 4 0 1 1 8 0z M5 21a7 6 0 1 1 14 0',
  link:'M14 4h6v6M20 4l-10 10M10 5H4v15h15v-6',
  list:'M8 6h13M8 12h13M8 18h13M3 6h.5M3 12h.5M3 18h.5',
  clock:'M21 12a9 9 0 1 1-18 0 9 9 0 1 1 18 0z M12 7v5l3 2',
  lock:'M5 11h14v10H5z M8 11V7a4 4 0 1 1 8 0v4',
  screen:'M3 4h18v13H3z M12 17v3 M8 20h8',
};
paths.investigation=paths.search;
const icon = (name, size=16) => `<svg width="${size}" height="${size}" viewBox="0 0 24 24" aria-hidden="true" fill="none" stroke="currentColor" stroke-width="1.8" stroke-linecap="round" stroke-linejoin="round"><path d="${paths[name]}"/></svg>`;
const esc = (str='') => String(str).replace(/[&<>"']/g,c=>({'&':'&amp;','<':'&lt;','>':'&gt;','"':'&quot;',"'":'&#39;'}[c]));
const states = {todo:'A fazer', 'in-progress':'Em andamento', review:'Em revisão', blocked:'Bloqueado', done:'Concluído', none:'Sem estado'};
const types = {enhancement:'Melhoria',bug:'Bug',documentation:'Docs',investigation:'Pesquisa',epic:'Épico',issue:'Issue'};
const pages = {board:'Quadro', decision:'Decisões', star:'Favoritas', activity:'Atividade'};
const statusArt = {
  todo:'<circle cx="10" cy="10" r="7.6" stroke-dasharray="2.5 2.5"/>',
  'in-progress':'<circle cx="10" cy="10" r="7.6"/><path d="M10 5v10a5 5 0 0 0 0-10" fill="currentColor" stroke="none"/>',
  review:'<circle cx="10" cy="10" r="7.6"/><circle cx="10" cy="10" r="3.2" stroke="none" fill="currentColor"/>',
  blocked:'<circle cx="10" cy="10" r="7.6"/><path d="M7 10h6"/>',
  done:'<circle cx="10" cy="10" r="8" fill="currentColor" stroke="none"/><path d="m6 10 2.7 2.7 5.4-5.4" stroke="white"/>',
  none:'<circle cx="10" cy="10" r="7.6"/>'
};
const statusIcon = key => `<svg class="status ${key}" width="17" height="17" viewBox="0 0 20 20" fill="none" stroke="currentColor" stroke-width="1.9" stroke-linecap="round" aria-hidden="true">${statusArt[key]}</svg>`;
const badge = kind => `<span class="badge ${kind}">${icon(kind,13)}${types[kind]}</span>`;
const time = iso => new Date(iso).toLocaleTimeString('pt-BR',{hour:'2-digit',minute:'2-digit'});
function relative(iso) {
  const delta = Math.max(0, Math.floor((Date.now()-Date.parse(iso))/1000));
  if (delta < 60) return 'agora';
  if (delta < 3600) return 'há '+Math.floor(delta/60)+' min';
  if (delta < 86400) return 'há '+Math.floor(delta/3600)+' h';
  return 'há '+Math.floor(delta/86400)+' d';
}
const empty = () => ({version:-1,issues:[],events:[],running:false});
let source = repo?'github':'demo', page = 'board', board = empty(), opened = null;
let milestone='', typeFilter='', query='', busy=false, loading=false, disconnected='';
let onlyConflicts=false;
let sequence=0, messageTimer, detailSeq=0;
const isDemo=()=>source==='demo';
const isCloud=()=>!isDemo()&&repo===decisionRepo;
const isLocal=()=>!isDemo()&&repo===localRepo&&Boolean(localLogin);
const canPublish=()=>isLocal()||isCloud();
const hasConflict=i=>!isDemo()&&Boolean(i?.stateConflicts?.length);
const conflictMarker=()=>`<span class="conflict-marker" role="img" aria-label="Divergência de estado" title="Divergência de estado">${icon('warning',15)}</span>`;
const awaitingCloud=i=>isCloud()&&i.pending&&i.labels.includes('human:decided');
const starKey=()=>`relentless:${isDemo()?repos[0]:repo}:${source}:favorites`;
const githubPath=(suffix='',force=false)=>`/api/github${suffix}?repo=${encodeURIComponent(repo)}${force?'&refresh=1':''}`;
const renderBody=text=>markdown(text,isDemo()?null:repo);
const favorites = () => new Set(JSON.parse(localStorage.getItem(starKey()) || '[]'));
const find = number => board.issues.find(i=>i.number===number);
const milestones = () => [...new Set(board.issues.map(i=>i.milestone).filter(Boolean))];
function toast(text) {
  const t=$('#toast');
  t.textContent=text; t.hidden=false; t.showPopover?.();
  clearTimeout(messageTimer);
  messageTimer=setTimeout(()=>{ t.hidePopover?.(); t.hidden=true; },3500);
}
function reflect(node, html) {
  if(node._previous!==html){node.innerHTML=html;node._previous=html;}
}
function filterIssues() {
  const stars=favorites();
  return board.issues.filter(i=>
    (page!=='star'||stars.has(i.number)) && (page!=='decision'||i.pending) &&
    (!milestone||i.milestone===milestone) && (!typeFilter||typeFilter===i.type) &&
    (!onlyConflicts||hasConflict(i)) &&
    (!query||[i.title,i.assignee,i.milestone,'#'+i.number].join(' ').toLocaleLowerCase().includes(query))
  );
}
function drawNav() {
  const pending=board.issues.filter(i=>i.pending).length;
  reflect($('#nav'),Object.entries(pages).map(([key,label])=>
    `<button data-page="${key}" aria-current="${page===key?'page':'false'}">${icon(key,17)}${label}${key==='decision'&&pending?`<span class="counter">${pending}</span>`:''}</button>`
  ).join(''));
  const ms=milestones();
  reflect($('#milestones'),ms.map((name,index)=>{
    const items=board.issues.filter(i=>i.milestone===name);
    const done=items.filter(i=>i.state==='done').length;
    return `<button data-milestone="${index}" title="${esc(name)} · ${done}/${items.length} concluídas" aria-pressed="${name===milestone}">
      <svg width="16" height="16" viewBox="0 0 20 20" fill="none" stroke-width="2.6" aria-hidden="true"><circle cx="10" cy="10" r="7" stroke="#dfe2e9"/><circle cx="10" cy="10" r="7" stroke="currentColor" stroke-dasharray="${44*done/items.length} 44" transform="rotate(-90 10 10)"/></svg>
      <span>${esc(name)}</span></button>`;
  }).join('') || '<p>Sem milestones</p>');
  const playing=board.running;
  const runButton=icon(playing?'pause':'play',14)+(playing?'Pausar':'Simular fluxo');
  reflect($('#simulator'),isDemo()?`
    <div class="mini-title">${icon('flask',15)} Simulação local</div>
    <p>${playing?'Os agentes simulados movem uma issue a cada 6 s.':'Veja os agentes moverem as issues sem alterar o GitHub.'}</p>
    <div class="inline"><button class="outline small" data-action="play">${runButton}</button>
    <button class="icon" title="Reiniciar simulação" aria-label="Reiniciar simulação" data-action="reset">${icon('reset',15)}</button></div>`:
    isCloud()?`<div class="mini-title">${icon('github',15)} GitHub conectado</div><p>Comente nas issues e confirme decisões pelo painel. Atualização a cada 20 s.</p>`:
    isLocal()?`<div class="mini-title">${icon('github',15)} GitHub conectado</div><p>Você pode comentar como @${esc(localLogin)} e confirmar decisões quando tiver permissão.</p>`:
    `<div class="mini-title">${icon('lock',15)} Somente leitura</div><p>Issues do GitHub atualizadas a cada 20 s. Os favoritos ficam neste navegador.</p>`);
  $('#playMobile').hidden=!isDemo();
  reflect($('#playMobile'),runButton);
}
function drawHeader() {
  for(const b of $$('[data-source]')) b.setAttribute('aria-pressed',b.dataset.source===source);
  const [owner,project]=isDemo()?['','Relentless']:repo.split('/');
  $('#owner').textContent=owner?owner+' / ':'';
  $('#project').textContent=project;
  $('#repo-picker').value=isDemo()?'':repo;
  $('#repo-picker').title=isDemo()?'Escolher repositório do GitHub':repo;
  $('#new').hidden=!isDemo();
  $('#title').textContent=pages[page];
  $('#tools').classList.toggle('activity',page==='activity');
  $('#count').hidden=page==='activity';
  $('#filter .marker').hidden=!(typeFilter||onlyConflicts);
  const filters=[];
  if (milestone) filters.push(['milestone',milestone]);
  if (typeFilter) filters.push(['type',types[typeFilter]]);
  if (onlyConflicts) filters.push(['conflicts','Só divergências']);
  if (page==='activity') filters.length=0;
  $('#context').hidden=!filters.length;
  reflect($('#context'),filters.map(([key,label])=>`<button class="chip" data-remove="${key}">${esc(label)} ${icon('close',13)}</button>`).join(''));
  $('#notice').hidden=!(board.error||disconnected);
  $('#notice').textContent=(disconnected||board.error||'')+(board.syncedAt?' Última atualização às '+time(board.syncedAt)+'.':'');
  const conflictFilter=isDemo()?'':`<section class="conflict-filter"><h2>Estado no GitHub</h2>
    <button data-action="conflicts" aria-pressed="${onlyConflicts}">${icon('warning',15)} Só divergências
      <span class="counter" title="Divergências no repositório">${board.issues.filter(hasConflict).length}</span></button></section>`;
  reflect($('#filters'),`<h2>Tipo de issue</h2>${Object.entries({'':'Todos os tipos',...types}).map(([k,v])=>
    `<button data-type="${k}">${icon(k||'list',15)}${v}${typeFilter===k?icon('check',15):''}</button>`).join('')}${conflictFilter}`);
}
function card(i,stars) {
  const user=i.assignee;
  const meta= i.pending?`<span class="waiting">${icon('decision',13)}${awaitingCloud(i)?'Aguardando o Cloud':'Decisão pendente'}</span>`:'';
  const role=user?`<span class="avatar ${i.state}" title="${esc(user)}" aria-label="${esc(user)}">${isDemo()?icon(i.pending?'person':'bot',15):esc(user.slice(0,2).toUpperCase())}</span>`:'';
  const conflict=hasConflict(i);
  return `<button class="card" data-open="${i.number}" data-card="${i.number}" aria-label="#${i.number} ${esc(i.title)}${conflict?' · Divergência de estado':''}">
    <span class="card-top"><span class="id">#${i.number}</span>${conflict?conflictMarker():''}${stars.has(i.number)?icon('star',13):''}<span class="space"></span>
    ${i.commentCount?`<span class="meta">${icon('comment',13)}${i.commentCount}</span>`:''}
    ${i.pr?`<span class="meta pr">${icon('pr',13)}${i.pr}</span>`:''}</span>
    <span class="card-title" title="${esc(i.title)}">${esc(i.title)}</span>${meta}
    <span class="card-bottom">${badge(i.type)}${role}</span>
  </button>`;
}
function events() {
  return board.events.length?board.events:board.issues.map(i=>({number:i.number,at:i.updatedAt,text:`#${i.number} · ${i.title}`,state:i.state})).sort((a,b)=>b.at.localeCompare(a.at));
}
function drawContent(animate=false) {
  const root=$('#content'), items=filterIssues(), stars=favorites();
  $('#count').textContent=items.length;
  const oldPos=new Map(animate?$$('.card',root).map(el=>[el.dataset.card,el.getBoundingClientRect()]):[]);
  const active=document.activeElement?.dataset.card;
  const scrollTop=new Map($$('.stack',root).map(el=>[el.dataset.column,el.scrollTop]));
  let html;
  if(board.version<0 && !disconnected) html='<div class="empty">Carregando issues…</div>';
  else if (page==='activity') {
    html=`<div class="rows">${events().map(e=>`<button class="event" ${e.number&&find(e.number)?`data-open="${e.number}"`:'disabled'}>
      ${icon('activity')}<span>${esc(e.text)}</span>${hasConflict(find(e.number))?conflictMarker():''}${e.state?statusIcon(e.state):''}<time>${relative(e.at)}</time></button>`).join('')||'<p>Nenhuma atividade registrada.</p>'}</div>`;
  } else if (!items.length) {
    const filtered=query||milestone||typeFilter||onlyConflicts;
    const msg=filtered?'Nenhuma issue com esses filtros':page==='star'?'Marque uma issue com a estrela para acompanhar aqui.':page==='decision'?'Nenhuma decisão pendente.':board.error||disconnected?'Sem conexão com a fonte de dados.':'Nenhuma issue neste projeto.';
    html=`<div class="empty">${icon(filtered?'search':page,26)}<b>${msg}</b><button data-action="clear" class="outline">${filtered?'Limpar filtros':'Voltar ao quadro'}</button></div>`;
  } else if(page==='board' && (isDemo() || !items.every(i=>i.state==='done'))) {
    html=`<div class="columns">${Object.keys(states).map(key=>{
      const issues=items.filter(i=>i.state===key);
      if(key==='none'&&!issues.length) return '';
      return `<section class="column"><div class="column-head">${statusIcon(key)}<h3>${states[key]}</h3><span>${issues.length}</span></div>
        <div class="stack" data-column="${key}">${issues.map(i=>card(i,stars)).join('')||'<span class="no-items">Sem issues</span>'}</div></section>`;
    }).join('')}</div>`;
  } else {
    const conflicts=items.filter(hasConflict).length;
    const archiveTitle=onlyConflicts?'Divergências de estado':conflicts?'Na coluna Concluído':
      query||milestone||typeFilter?'Concluídas':'Todas as issues foram concluídas';
    const archive=page==='board'?`<div class="archive-title">${onlyConflicts?icon('warning',15):statusIcon('done')} ${archiveTitle}</div>`:'';
    html=`<div class="rows">${archive}${items.map(i=>`<button class="row" data-open="${i.number}">${statusIcon(i.state)}<span class="id">#${i.number}</span>
      <span class="row-body"><b>${esc(i.title)}</b><small>${awaitingCloud(i)?'Aguardando o Cloud':esc(i.pending&&i.question?i.question:i.milestone||states[i.state])}</small></span>${hasConflict(i)?conflictMarker():''}${badge(i.type)}${icon('chevron')}</button>`).join('')}</div>`;
  }
  if(root._previous===html) return;
  reflect(root,html);
  for(const list of $$('.stack',root)) list.scrollTop=scrollTop.get(list.dataset.column)||0;
  if(active) $(`[data-card="${active}"]`,root)?.focus({preventScroll:true});
  if(!oldPos.size||matchMedia('(prefers-reduced-motion: reduce)').matches) return;
  for(const card of $$('.card',root)) {
    const prev=oldPos.get(card.dataset.card), to=card.getBoundingClientRect();
    if(!prev || Math.abs(prev.left-to.left)>10) {
      card.animate([{background:'#dbe8ff',transform:'translateY(-6px)'},{background:'white',transform:'none'}],{duration:1200});
    } else if(prev.top!==to.top) {
      card.animate([{transform:`translateY(${prev.top-to.top}px)`},{transform:'none'}],{duration:320});
    }
  }
}
function drawFooter() {
  const e=events()[0];
  reflect($('#recent'),`${icon('activity',16)}<span>${e?esc(e.text):'Atividade'}</span>${e?`<small>${relative(e.at)}</small>`:''}${icon('chevron',13)}`);
  const error=board.error||disconnected;
  $('#sync').textContent=error?'Sincronização pausada':board.syncedAt?`Atualizado às ${time(board.syncedAt)} · ${isDemo()?'2':'20'} s`:'Sincronizando…';
  $('.server .light').classList.toggle('offline',!!disconnected);
}
function draw(animate=false) {
  drawNav(); drawHeader(); drawContent(animate); drawFooter();
}
const drawer=$('#drawer'), modal=$('#modal');
function commentsHtml(comments) {
  return comments.map(c=>`<div class="comment"><b>${esc(c.author)}</b><small>${relative(c.at)}</small><div class="md">${renderBody(c.body)}</div></div>`).join('')||'<p class="muted">Sem comentários.</p>';
}
const historyDate = new Intl.DateTimeFormat('pt-BR',{dateStyle:'short',timeStyle:'medium'});
function elapsedLabel(ms, running, now, prefix='') {
  if(ms===null) return 'Indisponível';
  const live=running?`data-since="${now-ms}" data-prefix="${prefix}" aria-live="off"`:'';
  return `<span ${live}>${prefix}${durationText(ms)}</span>`;
}
function tickStageTimes() {
  if(!drawer.open||document.hidden) return;
  const now=Date.now();
  for(const el of $$('[data-since]',drawer)){
    const label=el.dataset.prefix+durationText(now-Number(el.dataset.since));
    if(el.textContent!==label) el.textContent=label;
  }
}
function totalTimesHtml(visits,now) {
  const totals=stageTotals(visits);
  if(totals.size===visits.length) return '';
  const rows=[...totals].map(([key,total])=>`<div>${statusIcon(key)}${states[key]}
    <span class="space"></span>${elapsedLabel(total.durationMs,total.current,now)}</div>`);
  return `<details class="stage-totals"><summary>Tempo total por etapa</summary>${rows.join('')}</details>`;
}
function historyHtml(history,state) {
  if(!history.length) return '<p class="muted">Nenhuma etapa registrada.</p>';
  const now=Date.now();
  const visits=stageVisits(history,state,now);
  const rows=visits.slice().reverse().map(event=>{
    const before=event.from===null?'Primeiro registro':states[event.from];
    const when=Number.isFinite(Date.parse(event.at))?historyDate.format(new Date(event.at)):'Data indisponível';
    return `<li>${statusIcon(event.to)}
      <div class="transition"><span>${before}</span>${icon('arrow',14)}<strong>${states[event.to]}</strong></div>
      <time datetime="${esc(event.at)}">${when}</time>
      <span class="actor">${esc(event.actor||'Autor não informado')}</span>
      <span class="stay${event.current?' current':''}" title="Tempo em ${states[event.to]}">
        ${icon('clock',13)}${elapsedLabel(event.durationMs,event.current,now,event.current?'Há ':'')}
      </span></li>`;
  });
  return `<ol class="timeline">${rows.join('')}</ol>${totalTimesHtml(visits,now)}`;
}
function showStageAge() {
  const current=$('.stay.current [data-since]',drawer);
  const age=$('#stage-age',drawer);
  if(!current||!age) return;
  age.dataset.since=current.dataset.since;
  age.dataset.prefix='há ';
  age.hidden=false;
  tickStageTimes();
}
async function loadDetail(number, current, resource, render) {
  const target=$('#'+resource,drawer);
  try {
    const rows=await request(githubPath(`/${number}/${resource}`));
    if(current===detailSeq) target.innerHTML=render(rows);
  } catch(err) {
    if(current===detailSeq) target.textContent=err.message;
  }
}
function decisionPanel(i,draft,editing) {
  if(!i.pending||i.githubState==='closed')return '';
  if(awaitingCloud(i))return `<section class="question"><b>${icon('decision')}Aguardando o Cloud</b>
    <p>O GitHub já tem a label <code>human:decided</code>. O Cloud remove a pendência ao iniciar a retomada.</p></section>`;
  const content=canPublish()?'<div id="decision" aria-live="polite"><p>Verificando opções no GitHub…</p></div>':
    isDemo()?`<p>${esc(i.question)}</p>${i.options.map((o,n)=>`<button class="outline" data-decide="${n}">${esc(o)} ${icon('chevron',14)}</button>`).join('')}`:
    '<p>Consulte o pedido nos comentários. Este repositório está em modo de leitura.</p>';
  const help=isDemo()?'Libera a issue na simulação.':isLocal()?'Ao confirmar, a issue volta para A fazer.':'Ao confirmar, você solicita a retomada pelo Cloud.';
  const editor=canPublish()||isDemo()?`<div id="decision-editor" ${canPublish()?'hidden':''}>
    <button type="button" id="write-decision" class="outline" aria-expanded="${editing}" aria-controls="custom-decision">
      ${icon('edit',16)} Escrever minha decisão ${icon('chevron',15)}
    </button>
    <form id="custom-decision" ${editing?'':'hidden'}>
      <label>Minha decisão<textarea id="decisionText" rows="4" maxlength="${isDemo()?4000:3700}" placeholder="Descreva o que deve acontecer a seguir…" required>${esc(draft)}</textarea></label>
      <div class="composer-actions"><small>${help}</small>
        <button class="primary" ${draft.trim()?'':'disabled'}>${isDemo()?'Registrar na simulação':'Revisar decisão'}</button></div>
    </form></div>`:'';
  return `<section class="question"><b>${icon('decision')}Decisão pendente</b>${content}${editor}</section>`;
}
function wireDecision(number,current,data) {
  const editor=$('#decision-editor',drawer);
  if(!editor)return;
  editor.hidden=false;
  const form=$('#custom-decision',editor), toggle=$('#write-decision',editor);
  const text=$('textarea',form), submit=$('button',form);
  if(isLocal()&&!data.options.length){
    toggle.hidden=true;
    form.hidden=false;
  }
  toggle.onclick=()=>{
    form.hidden=!form.hidden;
    toggle.setAttribute('aria-expanded',!form.hidden);
    if(!form.hidden)text.focus();
  };
  text.oninput=()=>{submit.disabled=!text.value.trim();};
  form.onsubmit=e=>{
    e.preventDefault();
    const body=text.value.trim();
    if(!e.isTrusted||busy||!body||current!==detailSeq||opened!==number)return;
    if(isDemo()){
      act('decide',{number,choice:'custom',body},()=>toast('Decisão registrada na simulação'));
    } else {
      reviewChoice(number,current,data,{key:'custom',body,preview:`☺️ **Decisão**\n\n${body}`});
    }
  };
}
function choiceTitle(o) {
  return o.key==='continue'?'Continuar execução':o.title.replaceAll('`','');
}
function decisionContext(data) {
  if(isLocal()&&data.unstructured){
    return data.partial?'':'<p>Consulte a descrição e os comentários abaixo antes de escrever sua decisão.</p>';
  }
  const reason=data.requestBody.match(/^- Stop reason: (.+)$/m)?.[1] ||
    data.requestBody.match(/^##+ Blocker: (.+)$/m)?.[1];
  return `${reason?`<p>${esc(reason.replaceAll('`',''))}</p>`:''}
    <details ${data.options.length?'':'open'}><summary>Ver pedido completo</summary><div class="md">${renderBody(data.requestBody)}</div></details>`;
}
async function loadDecision(number,current) {
  const root=$('#decision',drawer);
  if(!root)return;
  try {
    const data=await request(githubPath(`/${number}/decision`));
    if(current!==detailSeq)return;
    if(isLocal()&&(!data.updatedAt||data.updatedAt!==find(number)?.updatedAt)){
      throw new Error('A issue mudou. Atualize o quadro e confira a descrição e os comentários.');
    }
    const partialMessage=isLocal()?'Sua decisão já está no GitHub. Falta atualizar as labels da issue.':
      'Sua decisão já está no GitHub. Falta solicitar a retomada.';
    root.innerHTML=`${decisionContext(data)}
      ${data.partial?`<p>${partialMessage}</p>`:''}
      ${data.options.map(o=>`<button class="outline choice" type="button">
        ${o.key==='continue'?icon('play',16):o.key==='custom'?icon('edit',16):`<span class="choice-number">${esc(o.key)}</span>`}
        <span class="choice-label">${isLocal()&&data.partial?'Revisar decisão registrada':esc(choiceTitle(o))}${o.recommended?'<small>Recomendada</small>':''}</span>
        ${icon('chevron',16)}</button>`).join('')}`;
    if(data.partial)pauseComments();
    else wireDecision(number,current,data);
    root.parentElement.insertAdjacentHTML('beforeend',`<small class="decision-hint">Você revisa a escolha antes de confirmar como @${esc(data.login)}.</small>`);
    $$('.choice',root).forEach((button,index)=>{
      button.onclick=e=>{
        if(e.isTrusted&&current===detailSeq&&!busy)reviewChoice(number,current,data,data.options[index]);
      };
    });
  } catch(err) {
    if(current!==detailSeq)return;
    root.innerHTML=`<p>${esc(err.message)}</p><button class="outline small">Verificar novamente ${icon('refresh',14)}</button>`;
    $('button',root).onclick=async()=>{
      if(isLocal())await pull(true,false);
      if(current===detailSeq&&opened===number)openIssue(number);
    };
  }
}
function confirmationText(data) {
  if(isLocal()){
    const action=data.partial?'A decisão já foi publicada. A confirmação só atualiza as labels.':
      'Ao confirmar, você publica esta decisão no GitHub.';
    return `${action} A issue volta para <strong>A fazer</strong> (<code>state:todo</code>) com <code>human:decided</code> no lugar de <code>human:pending</code>. A issue continua aberta. A confirmação não inicia agentes nem concede aprovações.`;
  }
  const explanation=data.partial?'A decisão já está no GitHub. A confirmação adiciona':
    'A confirmação publica a decisão acima e adiciona';
  return `${explanation} <code>human:decided</code> como <strong>@${esc(data.login)}</strong>. Isso pode iniciar uma nova execução no Cloud.`;
}
function reviewChoice(number,current,data,choice) {
  const project=repo;
  const label=data.partial?(isLocal()?'Atualizar labels':'Solicitar retomada'):'Confirmar decisão';
  modal.innerHTML=`<div class="modal-head"><h1 id="modalTitle">Confirmar decisão em #${number}?</h1>
    <button data-action="close" class="icon" aria-label="Fechar">${icon('close',18)}</button></div>
    <div class="confirmation"><span class="muted">${esc(project)} · @${esc(data.login)}</span>
    <div class="answer md">${renderBody(choice.preview)}</div>
    ${choice.detail?`<div class="md choice-detail">${renderBody(choice.detail)}</div>`:''}
    <p>${confirmationText(data)}</p>
    <p id="decision-error" role="alert" hidden></p>
    <div class="form-bottom"><button class="outline" data-action="close" autofocus>Cancelar</button>
      <button id="confirm-choice" class="primary">${label}</button></div></div>`;
  modal.showModal();
  const submit=$('#confirm-choice',modal);
  submit.onclick=async e=>{
    if(!e.isTrusted||busy||!modal.open||submit.disabled)return;
    const buttons=$$('button',modal);
    const fail=message=>{
      const error=$('#decision-error',modal);
      error.textContent=message;
      error.hidden=false;
      for(const b of buttons)b.disabled=false;
      submit.textContent='Rever opções';
      submit.onclick=()=>{modal.close();if(opened===number)openIssue(number);};
    };
    if(!canPublish()||project!==repo||current!==detailSeq||opened!==number){
      fail('A issue mudou. Confira o pedido atualizado.');
      return;
    }
    busy=true; ++sequence; loading=false;
    buttons.forEach(b=>b.disabled=true);
    submit.textContent='Enviando…';
    try {
      await request(`/api/github/${number}/decision`,{
        action:'confirm',repo:project,ticket:data.ticket,choice:choice.key,
        ...(choice.key==='custom'&&!data.partial?{body:choice.body}:{})
      });
    } catch(err) {
      fail(err instanceof TypeError?'Sem confirmação do servidor. Confira a issue antes de repetir.':err.message);
      return;
    } finally { busy=false; }
    modal.close();
    const message=isLocal()?'Decisão registrada. A issue voltou para A fazer.':'Decisão registrada. Retomada solicitada ao Cloud.';
    if(current===detailSeq&&opened===number){
      if(isCloud())pauseComments();
      $('#decision-editor',drawer).hidden=true;
      $('.decision-hint',drawer)?.remove();
      $('#decision',drawer).textContent=message;
    }
    toast(message);
    await pull(true,false);
  };
}
modal.addEventListener('cancel',e=>{if(busy)e.preventDefault();});
function pauseComments() {
  const form=$('#comment',drawer);
  if(!form)return;
  form.hidden=true;
  $('#comment-jump',drawer).hidden=true;
  $('#comment-paused',drawer).hidden=false;
}
function commentPanel(i,draft) {
  if(!isDemo()&&!canPublish())return '';
  const login=isLocal()?localLogin:repo?.split('/')[0];
  const help=isDemo()?'Visível apenas na simulação.':`Publicar como @${esc(login)} no GitHub.`;
  return `<form id="comment">
    <label>Adicionar comentário<textarea id="commentText" maxlength="4000" rows="3" placeholder="Escreva um comentário em Markdown…" required>${esc(draft)}</textarea></label>
    <div class="composer-actions"><small>${help}${i.pending?' A decisão continua pendente.':''}</small>
    <button class="primary" ${draft.trim()?'':'disabled'}>${isDemo()?'Comentar':'Publicar comentário'}</button></div>
    <span role="alert" hidden></span></form>
    <p id="comment-paused" class="muted" hidden>${i.githubState==='closed'?
      'Comentários pelo painel indisponíveis enquanto esta issue com decisão pendente estiver fechada.':
      isLocal()?'Comentários pausados até a conclusão do registro da decisão.':
      'Comentários pausados até o Cloud retomar a issue.'}</p>`;
}
function wireComment(i,current) {
  const form=$('#comment',drawer);
  if(!form)return;
  const text=$('textarea',form), submit=$('button',form), error=$('[role=alert]',form);
  $('#comment-jump',drawer).onclick=()=>{
    text.scrollIntoView({block:'center'});
    text.focus({preventScroll:true});
  };
  if(canPublish()&&i.labels.includes('human:pending')&&(!i.pending||i.labels.includes('human:decided')))pauseComments();
  text.oninput=()=>{submit.disabled=!text.value.trim();};
  form.onsubmit=async e=>{
    e.preventDefault();
    const body=text.value.trim();
    if(!e.isTrusted||busy||!body||form.hidden||current!==detailSeq||opened!==i.number)return;
    if(isDemo()){
      act('comment',{number:i.number,body},()=>drawer.scrollTop=drawer.scrollHeight);
      return;
    }
    if(!canPublish())return;
    busy=true; ++sequence; loading=false;
    submit.disabled=text.disabled=true;
    error.hidden=true;
    submit.textContent='Publicando…';
    try {
      await request(`/api/github/${i.number}/comments`,{action:'comment',repo,updatedAt:i.updatedAt,body});
      text.value='';
      form.dataset.published='true';
      toast('Comentário publicado no GitHub.');
    } catch(err) {
      error.textContent=err instanceof TypeError?'Sem confirmação. Confira a conversa antes de repetir.':err.message;
      error.hidden=false;
      return;
    } finally {
      busy=false; text.disabled=false; submit.disabled=!text.value.trim();
      submit.textContent='Publicar comentário';
    }
    await pull(true,false);
    if(current===detailSeq)openIssue(i.number);
  };
}
function starButton() {
  const on=favorites().has(opened), el=$('[data-action=star]',drawer);
  el.setAttribute('aria-pressed',on);
  el.title=on?'Remover dos favoritos':'Adicionar aos favoritos';
  el.setAttribute('aria-label',el.title);
}
const conflictMessages = {
  'multiple-state-labels':'A issue tem mais de uma label de estado.',
  'closed-with-pending-decision':'A issue está fechada no GitHub e a decisão pendente foi preservada pela label human:pending. O fluxo de decisão fica indisponível enquanto a issue estiver fechada.',
  'closed-without-done':'A issue está fechada no GitHub e não tem a label state:done.',
  'open-with-done':'A issue está aberta no GitHub e já tem a label state:done.',
};
const closureReasons = {completed:'Concluída', not_planned:'Não planejada', duplicate:'Duplicada'};
function githubStatus(i) {
  if(isDemo()) return '';
  if(i.githubState==='open') return '<dt>Status no GitHub</dt><dd>Aberta</dd>';
  if(i.githubState==='closed') {
    const reason=Object.hasOwn(closureReasons,i.githubStateReason)?closureReasons[i.githubStateReason]:'';
    return `<dt>Status no GitHub</dt><dd>Fechada${reason?` · ${reason}`:''}</dd>`;
  }
  return '';
}
function conflictNotice(i) {
  if(!hasConflict(i)) return '';
  const labels=i.labels.filter(label=>label.startsWith('state:'));
  return `<div class="conflict-notice">${icon('warning',17)}<div>
    <strong>Divergência de estado</strong>
    <p>${i.stateConflicts.map(key=>conflictMessages[key]).join(' ')}</p>
    <p>Labels de estado: ${labels.length?labels.map(label=>`<code>${esc(label)}</code>`).join(', '):'nenhuma'}. Coluna do quadro: <b>${states[i.state]}</b>.</p>
    </div></div>`;
}
async function openIssue(number) {
  const i=find(number);
  if(!i){drawer.close();return;}
  const same=drawer.open&&opened===number;
  const draft=same?$('#commentText',drawer)?.value||'':'';
  const published=same&&$('#comment',drawer)?.dataset.published==='true';
  const decisionDraft=same?$('#decisionText',drawer)?.value||'':'';
  const editing=same&&$('#custom-decision',drawer)?.hidden===false;
  const focused=same&&document.activeElement?.matches('#commentText,#decisionText')?document.activeElement.id:null;
  const caret=focused?[document.activeElement.selectionStart,document.activeElement.selectionEnd]:null;
  const scroll=same?drawer.scrollTop:0;
  opened=number;
  const current=++detailSeq;
  const actions= isDemo() && !i.pending ?
    `<label class="move">Mover para<span class="select-wrap"><select id="move">${Object.entries(states).filter(([k])=>k!=='none').map(([key,v])=>`<option value="${key}" ${i.state===key?'selected':''}>${v}</option>`).join('')}</select>${icon('chevron',16)}</span></label>` : '';
  const decide=decisionPanel(i,decisionDraft,editing);
  const sourceLabel=isDemo()?'Simulação local':isCloud()?'GitHub · Cloud':isLocal()?`GitHub · @${esc(localLogin)}`:'GitHub · Somente leitura';
  drawer.innerHTML=`<div class="drawer-top"><span class="id">#${i.number}</span><span class="muted">· ${sourceLabel}</span>
    <span class="space"></span>${isDemo()||canPublish()?`<button id="comment-jump">${icon('comment',15)} Comentar</button>`:''}
    <button class="icon" data-action="star">${icon('star',18)}</button><button class="icon" aria-label="Fechar" data-action="close">${icon('close',19)}</button></div>
    <div class="fields"><h1>${esc(i.title)}</h1>
    <div class="inline">${statusIcon(i.state)}<span>${states[i.state]} <span id="stage-age" hidden></span></span> ${badge(i.type)}</div>
    ${conflictNotice(i)}
    <dl><dt>Milestone</dt><dd>${esc(i.milestone||'Sem milestone')}</dd><dt>Responsável</dt><dd>${esc(i.assignee||'Sem responsável')}</dd>
    ${githubStatus(i)}
    ${i.pr?`<dt>Pull request</dt><dd>${icon('pr',13)} #${i.pr}</dd>`:''}
    <dt>Atualização</dt><dd>${relative(i.updatedAt)}</dd></dl>
    ${decide}${actions}
    <h3>Descrição</h3><div class="description md">${renderBody(i.body||'Sem descrição.')}</div>
    ${!isDemo()?`<a class="issue-link" target="_blank" rel="noopener noreferrer" href="https://github.com/${esc(repo)}/issues/${i.number}">Ver no GitHub ${icon('link',14)}</a>`:''}
    <h3 id="history-heading">Histórico de etapas</h3>
    <section id="history" aria-labelledby="history-heading">${isDemo()?historyHtml(i.history||[],i.state):'<span class="muted">Carregando histórico…</span>'}</section>
    <h3>Comentários · ${i.commentCount}</h3><div id="comments">${!isDemo()&&i.commentCount?'Carregando…':commentsHtml(i.comments||[])}</div>
    ${commentPanel(i,draft)}
    </div>`;
  starButton();
  wireComment(i,current);
  if(!drawer.open) drawer.showModal();
  const restoreFocus=()=>{
    const field=focused&&$('#'+focused,drawer);
    if(field&&current===detailSeq&&!modal.open){
      field.focus({preventScroll:true});
      field.setSelectionRange(...caret);
    }
  };
  drawer.scrollTop=scroll;
  if(isDemo()){
    wireDecision(number,current);
    showStageAge();
    restoreFocus();
  }
  else {
    if(focused==='commentText')restoreFocus();
    await Promise.all([
      loadDecision(number,current).then(()=>{if(focused==='decisionText')restoreFocus();}),
      loadDetail(number,current,'history',rows=>historyHtml(rows,i.state)).then(()=>{
        if(current===detailSeq) showStageAge();
      }),
      (i.commentCount||published) && loadDetail(number,current,'comments',commentsHtml)
    ]);
    if(current===detailSeq&&(published||document.activeElement===$('#commentText',drawer))){
      $('#comment',drawer)?.scrollIntoView({block:'end'});
    }
  }
}
function showModal(reset) {
  const title=reset?'Reiniciar simulação?':'Nova issue';
  modal.innerHTML=`<div class="modal-head"><h1 id="modalTitle">${title}</h1><button data-action="close" class="icon" aria-label="Fechar">${icon('close',18)}</button></div>
    <form id="${reset?'resetForm':'createForm'}">
    ${reset?'<p>Isso restaura as 13 issues de exemplo e descarta as mudanças da simulação em todas as abas.</p>':`
      <label>Título<input name="title" maxlength="120" placeholder="O que precisa ser feito?" required autofocus></label>
      <label>Descrição<textarea name="body" maxlength="4000" rows="4" placeholder="Contexto e critérios de aceite"></textarea></label>
      <div class="pair"><label>Tipo<span class="select-wrap"><select name="type">${Object.entries(types).map(([k,v])=>`<option value="${k}">${v}</option>`).join('')}</select>${icon('chevron',16)}</span></label>
      <label>Milestone<span class="select-wrap"><select name="milestone"><option value="">Sem milestone</option>${milestones().map(v=>`<option ${v===milestone?'selected':''}>${esc(v)}</option>`).join('')}</select>${icon('chevron',16)}</span></label></div>`}
    <div class="form-bottom"><span class="muted">${icon('flask',14)} Simulação local</span><span class="space"></span>
    <button type="button" data-action="close" class="outline">Cancelar</button><button class="primary">${reset?'Reiniciar':'Criar issue'}</button></div></form>`;
  modal.showModal();
}
async function request(path, data) {
  const opts={headers:{'X-Board':token},cache:'no-store'};
  if(data) {
    opts.method='POST'; opts.headers['Content-Type']='application/json'; opts.body=JSON.stringify(data);
  }
  const response=await fetch(path,opts);
  const result=await response.json();
  if(!response.ok) throw new Error(result.error||'O servidor não respondeu.');
  return result;
}
function update(next) {
  const prev=board, changed=prev.version!==next.version;
  const oldIssue=find(opened);
  board=next;
  disconnected='';
  if(changed) {
    draw(prev.version>=0);
    if(opened && JSON.stringify(oldIssue)!==JSON.stringify(find(opened))) openIssue(opened);
  } else { drawHeader();drawFooter(); }
}
async function pull(force=false,notify=true) {
  if(busy || loading) return;
  const id=++sequence;
  loading=true;
  if(force) $('#refresh').classList.add('spin');
  try {
    const next=await request(isDemo()?'/api/demo':githubPath('',force));
    if(id===sequence) {
      update(next);
      if(force&&notify&&!next.error) toast('Quadro atualizado');
    }
  } catch(err) {
    if(id!==sequence)return;
    disconnected=err instanceof TypeError?'Servidor local indisponível.':err.message;
    draw();
  } finally {
    if(id===sequence) {loading=false; $('#refresh').classList.remove('spin');}
  }
}
async function act(action,data={},done) {
  if(!isDemo() || busy)return;
  busy=true; ++sequence; loading=false;
  $('#refresh').classList.remove('spin');
  try {
    const next=await request('/api/demo',{...data,action,version:board.version});
    if(action==='comment'&&$('#commentText')) $('#commentText').value='';
    update(next);
    if(done)done();
  } catch(err) {
    toast(err instanceof TypeError?'Sem conexão com o servidor local.':err.message);
    busy=false; await pull();
    if(opened)openIssue(opened);
  } finally {busy=false;}
}
function clearFilters() {
  milestone=typeFilter=query=$('#search').value='';
  onlyConflicts=false;
}
function hideMenu() {
  $('#filters').hidden=true;
  $('#filter').setAttribute('aria-expanded','false');
}
const mobile=matchMedia('(max-width: 900px)');
function closeSide(){
  $('#app').classList.remove('expanded');
  $('#shade').hidden=true;
}
function go(key) {
  page=key;
  clearFilters();closeSide();draw();
  $('#content').scrollLeft=0;
}
function switchSource(next, nextRepo=repo) {
  if(busy || (next===source && repo===nextRepo)) { drawHeader(); return; }
  if(next==='github'&&!repos.includes(nextRepo))return;
  ++sequence; ++detailSeq; loading=false; disconnected=''; source=next; repo=nextRepo; board=empty();
  if(isDemo()) localStorage.removeItem(selectionKey);
  else localStorage.setItem(selectionKey,repo);
  $('#refresh').classList.remove('spin');
  $('#content').scrollTop=0;
  go('board');pull();
}
const actions={
  sidebar(){
    if(mobile.matches) $('#shade').hidden=!$('#app').classList.toggle('expanded');
    else $('#app').classList.toggle('collapsed');
  },
  filter(){const menu=$('#filters');menu.hidden=!menu.hidden;$('#filter').setAttribute('aria-expanded',!menu.hidden);},
  conflicts(){onlyConflicts=!onlyConflicts;hideMenu();draw();$('#filter').focus();},
  create(){showModal(false);},
  play(){act(board.running?'pause':'play',{},closeSide);},
  reset(){showModal(true);},
  refresh(){pull(true);},
  activity(){go('activity');},
  clear(){go('board');},
  close(){(modal.open?modal:drawer).close();},
  star(){
    const stars=favorites();
    if(stars.has(opened))stars.delete(opened);else stars.add(opened);
    localStorage.setItem(starKey(),JSON.stringify([...stars]));
    starButton();drawContent();
  }
};
document.addEventListener('click',e=>{
  if(!e.target.closest('.filter-wrap'))hideMenu();
  const el=e.target.closest('button');
  if(!el||el.disabled)return;
  const d=el.dataset;
  if(d.action)actions[d.action]();
  if(d.source)switchSource(d.source);
  if(d.page)go(d.page);
  if(d.milestone!==undefined) {
    const name=milestones()[d.milestone];
    milestone=milestone===name?'':name;page='board';closeSide();draw();
  }
  if(d.type!==undefined){typeFilter=d.type;hideMenu();draw();}
  if(d.remove){
    if(d.remove==='type') typeFilter='';
    else if(d.remove==='conflicts') onlyConflicts=false;
    else milestone='';
    draw();
  }
  if(d.open)openIssue(Number(d.open));
  if(d.decide!==undefined)act('decide',{number:opened,choice:Number(d.decide)},()=>{
    drawer.close();toast('Decisão registrada na simulação');
  });
});
document.addEventListener('submit',e=>{
  e.preventDefault();
  if(e.target.id==='resetForm')act('reset',{},()=>{
    modal.close();localStorage.removeItem(starKey());go('board');toast('Simulação reiniciada');
  });
  if(e.target.id==='createForm')act('create',Object.fromEntries(new FormData(e.target)),()=>{
    modal.close();go('board');
    const number=board.events[0].number;
    $(`[data-card="${number}"]`)?.scrollIntoView({block:'nearest',inline:'nearest'});
    toast(`Issue #${number} criada na simulação`);
  });
});
drawer.addEventListener('change',e=>{
  if(e.target.id==='move') act('move',{number:opened,state:e.target.value});
});
drawer.addEventListener('close',()=>{opened=null;++detailSeq;});
for(const dialog of [drawer,modal])dialog.addEventListener('click',e=>{
  if(e.target!==dialog||busy)return;
  const rect=dialog.getBoundingClientRect();
  if(e.clientX<rect.left||e.clientX>rect.right||e.clientY<rect.top||e.clientY>rect.bottom)dialog.close();
});
$('#search').addEventListener('input',e=>{query=e.target.value.trim().toLocaleLowerCase();drawContent();});
document.addEventListener('keydown',e=>{
  if(modal.open||drawer.open)return;
  if(e.key==='Escape'){hideMenu();closeSide();$('#search').blur();}
  if(e.key==='/'&&e.target!==$('#search')&&page!=='activity'){
    e.preventDefault();$('#search').focus();
  }
});
window.addEventListener('storage',()=>{drawContent();if(opened)starButton();});
mobile.addEventListener('change',closeSide);
for(const el of $$('[data-icon]')) el.innerHTML=icon(el.dataset.icon);
$('#port').textContent=':'+location.port;
const picker=$('#repo-picker');
if(!repo) {
  $('.source').hidden=picker.hidden=$('#repo-arrow').hidden=true;
} else {
  const placeholder=new Option('Escolher repositório','');
  placeholder.disabled=placeholder.hidden=true;
  picker.add(placeholder);
  for(const name of repos) picker.add(new Option(name,name));
  picker.addEventListener('change',()=>switchSource('github',picker.value));
}
draw();pull();
setInterval(()=>{if(!document.hidden) pull();},2000);
setInterval(tickStageTimes,1000);
document.addEventListener('visibilitychange',()=>{if(!document.hidden){tickStageTimes();pull();}});
