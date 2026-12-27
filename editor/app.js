"use strict";
const $=s=>document.querySelector(s), modal=$("#modal");
const esc=v=>String(v??"").replaceAll("&","&amp;").replaceAll("<","&lt;").replaceAll(">","&gt;").replaceAll('"',"&quot;").replaceAll("'","&#39;");
const send=(action,data)=>window.webkit.messageHandlers.editor.postMessage({action,...data});
const btn=(a,t,id="",cls="",disabled=false)=>`<button data-act="${a}" data-id="${esc(id)}" class="${cls}" ${disabled?"disabled":""}>${esc(t)}</button>`;
const title=p=>p.title.trim()||db.image(p.ids[0]).filename;
let previewVersion=0;
const photo=(id,lazy=false)=>db.noPreview.has(id)?'<div class="empty">No preview</div>':`<img ${lazy?'loading="lazy"':""} draggable="false" alt="${esc(db.image(id).filename)}" src="photo://preview/${db.image(id).sha256}?id=${encodeURIComponent(id)}&amp;v=${previewVersion}">`;
let db,current,index=0,sorting="original",picked=new Set(),subset="all",sortLibrary=false,drag,mode,timer,locked=false;
let postFilter="unposted";
const statusLabel=p=>`<span class="publication ${p.posted?"posted":""}">${p.posted?"Posted":"Not posted"}</span>`;
const dropTarget=p=>p.posted?"":`data-target="${esc(p.id)}"`;
const mergeOptions=p=>db.posts.filter(x=>x!==p&&!x.posted);
const selected=()=>db?.post(current);
function notify(text){
  const node=$("#toast");
  if(modal.open)modal.append(node);else document.body.append(node);
  node.textContent=text;node.hidden=false;clearTimeout(timer);timer=setTimeout(()=>node.hidden=true,4800)
}
function show(html,small=false){
  document.body.append($("#toast"));$("#toast").hidden=true;
  modal.className=small?"small":"";modal.innerHTML=html;
  if(!modal.open)modal.showModal()
}
function related(id){
  const i=db.image(id);
  const match=i.duplicate_of||i.similar_images?.[0];
  if(match&&db.images.has(match))return match;
  const other=[...db.images.values()].find(x=>x.duplicate_of===id||x.similar_images?.includes(id));
  if(other)return other.id;
  return [...db.images.values()].find(x=>x.id!==id&&x.source_directory===i.source_directory&&x.filename===i.nearest_match?.filename)?.id
}
function head(){
  $("#saved").textContent=db?(db.dirty?"Unsaved changes":"Saved"):"";
  for(const [a,enabled] of Object.entries({undo:db?.past.length,redo:db?.future.length,save:db,refresh:db?.images.size}))
    $(`header [data-act="${a}"]`).disabled=!enabled||locked;
  if(db)send("dirty",{value:db.dirty});
}
function refreshProgress(done,total){
  $("#refresh").textContent=`Refreshing… ${done} / ${total}`;
}
function applyRefresh({missing,noPreview,failures,updates={},repaired=0,warnings=[]}){
  for(const [id,hash] of Object.entries(updates)){
    Object.assign(db.image(id),{sha256:hash,thumbnail:`thumbnails/${hash}.jpg`});
  }
  db.missing=new Set(missing);
  db.noPreview=new Set(noPreview);
  previewVersion++;
  render();
  const changed=Object.keys(updates).length;
  const unchanged=db.images.size-changed-repaired-failures.length;
  const summary=`${db.images.size} checked · ${changed} updated · ${repaired} repaired · ${unchanged} unchanged · ${failures.length} unavailable`;
  if(!failures.length&&!warnings.length){notify(summary);return}
  show(`<h2>Preview refresh</h2><p>${summary}</p>
    ${failures.length?"<p>Previous previews were kept where available. Check these files and try again.</p>":""}
    <ul>${[...failures,...warnings].map(name=>`<li>${esc(name)}</li>`).join("")}</ul>${btn("close","Done")}`,true);
}
function list(){
  let posts=db.posts.filter(p=>postFilter==="all"||p.posted===(postFilter==="posted"));
  if(sorting==="score")posts.sort((a,b)=>(db.score(b)??-1)-(db.score(a)??-1));
  return posts;
}
function updateCounts(){
  $("#foot").innerHTML=`<b>${db.images.size} photos</b> · ${db.state.known.length-db.unassigned.length-db.state.excluded.length} assigned · ${db.unassigned.length} unassigned · ${db.state.excluded.length} excluded · ${db.missing.size} missing <span class="space"></span>${db.posts.length} posts`;
}
function render(){
  head();if(!db)return;
  const scroll=$(".list")?.scrollTop||0;
  const posts=list(),total=db.posts.length,posted=db.posts.filter(p=>p.posted).length;
  const filters=[["unposted","Not posted",total-posted],["posted","Posted",posted],["all","All",total]];
  if(!posts.some(p=>p.id===current)){current=posts[0]?.id;index=0}
  const p=selected();
  $("#project").textContent=db.name+"  ▾";
  updateCounts();
  $("#main").innerHTML=`<aside><div class="pad"><div class="row"><h2>Posts</h2><span class="space"></span>${btn("sort",sorting==="score"?"Score ↓":"Original ↕")}</div>
  <div class="tabs" aria-label="Filter posts">${filters.map(([key,label,count])=>
    `<button data-act="filter" data-id="${key}" aria-pressed="${postFilter===key}" class="${postFilter===key?"active":""}">${label} (${count})</button>`).join("")}</div>
  </div>
  <div class="list">${posts.map(x=>`<button class="post ${x===p?"active":""}" data-act="post" data-id="${esc(x.id)}" ${dropTarget(x)}>${photo(x.ids[0],true)}<span><b>${esc(title(x))}</b><span>${x.ids.length===1?"Single":x.ids.length+" photos"} · ${db.score(x)??"–"} / 100</span>${statusLabel(x)}</span>${x.stale?'⚠':""}</button>`).join("")||'<p class="pad muted">No posts in this view.</p>'}</div>
  <div class="tools">${btn("new","+ New post")}${btn("library","Library")}</div></aside>
  <section></section><article></article>`;
  $(".list").scrollTop=scroll;
  if(!p){
    const message=postFilter==="posted"?"Nothing posted yet":total?"All posts are published":"No posts yet";
    $("section").innerHTML=`<div class="welcome"><h2>${message}</h2><p class="pad">${total?"Choose a different filter to see other posts.":"Choose photos from the library to create a post."}</p>${total?btn("filter","Show all","all"):btn("new","Choose photos","","primary")}</div>`;return
  }
  stage();
  const readOnly=p.posted?"readonly":"";
  const field=(k,name,hint="",rows=0)=>`<label for="${k}">${name}</label>`+(rows?`<textarea rows="${rows}" id="${k}" data-field="${k}" ${readOnly} placeholder="${hint}">${esc(p[k])}</textarea>`:`<input id="${k}" data-field="${k}" ${readOnly} placeholder="${hint}" value="${esc(p[k])}">`);

  $("article").innerHTML=`<div class="fields">
    <div class="row"><h2>Post details</h2><span class="space"></span>${statusLabel(p)}</div>
    ${field("title","Title","Internal title")}
    ${field("caption","Caption","Write a caption…",6)}
    ${field("hashtags","Hashtags","Separate tags with spaces",2)}<div class="chips"></div>
    <label for="location">Location</label>
    <div class="row"><input id="location" data-field="location" ${readOnly} placeholder="Landmark or place" value="${esc(p.location)}" autocomplete="off">${p.posted?"":btn("searchPlace","Search Maps")}</div>
    <div id="places" aria-live="polite"></div>
    <p id="stale" class="warn"></p>
    <div class="row">${btn("preview","Preview")}${p.posted?"":btn("merge","Merge…","","",!mergeOptions(p).length)+btn("delete","Delete…","","danger")}</div>
    </div>`;
  details()
}
let searchNumber=0;
async function searchPlaces(){
  const field=$("#location"), panel=$("#places"), query=field.value.trim();
  const number=++searchNumber;
  if(!query){panel.textContent="Enter a place to search Apple Maps.";field.focus();return}
  panel.textContent="Searching Apple Maps…";
  try{
    const results=await send("places",{query});
    if(number!==searchNumber||panel!==$("#places"))return;
    panel.innerHTML=results.length ? results.map(result=>
      `<button data-act="usePlace" data-id="${esc(result.name)}"><b>${esc(result.name)}</b><span>${esc(result.detail)}</span></button>`
    ).join("") : "No results. Try another name or keep your entry.";
  }catch(e){
    if(number===searchNumber)panel.textContent="Maps unavailable. You can enter a location manually.";
  }
}
function details(){
  const p=selected();
  $("#stale").textContent=p.stale?"Photos or location changed. Review the caption and hashtags.":"";
  $(".chips").innerHTML=p.posted?"":tags(p.hashtags).map(t=>btn("removeTag","#"+t+" ×",t,"chip")).join("")
}
function stage(){
  const p=selected();if(!p)return;
  index=Math.max(0,Math.min(index,p.ids.length-1));
  const id=p.ids[index],i=db.image(id),single=p.ids.length===1;
  $("section").innerHTML=`<div class="row"><b>${single?"Single photo":"Carousel"}</b> · ${db.score(p)??"–"} / 100<span class="space"></span>${related(id)?btn("similar","Compare"):""}${p.posted?"":btn("library","+ Add photos")}</div>
  <div class="stage" ${dropTarget(p)}>${photo(id)}${single?"":btn("prev","‹","","prev")+btn("next","›","","next")}${btn("zoom","⤢","","zoom")}</div>
  <div><div class="row"><b>${esc(i.filename)}</b><span class="muted">Score ${i.aesthetics?.score??"–"}</span><span class="space"></span>${index+1} / ${p.ids.length}</div>
  <p class="warn">${db.missing.has(id)?"Original missing. ":""}${i.flags.includes("near_duplicate")?"Similar photo detected. ":""}${i.duplicate_of?"Exact duplicate.":""}</p>
  <div class="strip">${p.ids.map((v,n)=>`<button ${p.posted?'draggable="false"':`draggable="true" data-photo="${esc(v)}" data-index="${n}"`} data-act="thumb" data-id="${n}" class="thumb ${index===n?"selected":""}">${photo(v)}<span>${n?n+1:"Cover"}</span></button>`).join("")}</div></div>
  ${p.posted?"":`<div class="controls">${btn("left","←","","",!index)}${btn("right","→","","",index===p.ids.length-1)}${btn("cover","Set cover","","",!index)}${btn("split","Split out","","",single)}${btn("remove","Remove")}${btn("exclude","Exclude","","danger")}</div>`}`;
  $(".strip .selected")?.scrollIntoView({block:"nearest",inline:"nearest"})
}
function library(){
  const scroll=$(".library")?.scrollTop||0;
  const free=new Set(db.unassigned),excluded=new Set(db.state.excluded);
  const protectedSelection=[...picked].some(id=>db.owner(id)?.posted);
  const cannotMove=!picked.size||protectedSelection;
  let ids=db.state.known.filter(id=>subset==="all"||subset==="unassigned"&&free.has(id)||subset==="excluded"&&excluded.has(id)||subset==="similar"&&db.image(id).flags.some(x=>x.includes("duplicate"))||subset==="missing"&&db.missing.has(id));
  if(sortLibrary)ids.sort((a,b)=>(db.image(b).aesthetics?.score??-1)-(db.image(a).aesthetics?.score??-1));
  show(`<div class="row"><h2>${mode==="new"?"Create a post":"Photo library"}</h2><span class="space"></span>${btn("close","Done")}</div>
  <div class="row pad">${["all","unassigned","similar","excluded","missing"].map(x=>btn("subset",x[0].toUpperCase()+x.slice(1),x,x===subset?"active":"")).join("")}<span class="space"></span>${btn("libsort",sortLibrary?"Score ↓":"Original ↕")}</div>
  <div class="library">${ids.map(id=>{
    const i=db.image(id),owner=db.owner(id);
    return `<button title="${esc(i.source_directory)}" class="card ${picked.has(id)?"selected":""}" data-act="pick" data-id="${esc(id)}">${photo(id,true)}<em>${i.aesthetics?.score??"–"}</em><span>${owner?.posted?"Posted · ":""}${esc(i.filename)} · ${esc(i.duplicate_of?"Duplicate":excluded.has(id)?"Excluded":owner?title(owner):"Unassigned")}</span></button>`
  }).join("")||"<p>No photos here.</p>"}</div>
  <div class="row"><b>${picked.size} selected</b>${btn("compare","Enlarge / compare","","",picked.size<1||picked.size>2)}${btn("restore","Unassign","","",cannotMove)}${btn("libexclude","Exclude","","",cannotMove)}<span class="space"></span>${selected()&&!selected().posted&&mode!=="new"?btn("add","Move to current post","","",cannotMove):""}${btn("create","Create post","","primary",cannotMove)}</div>
  <p class="muted">${protectedSelection?"Posted photos are read-only. You can still enlarge or compare them.":"Moving a photo removes it from its previous post. Empty posts are removed."}</p>`);
  $(".library").scrollTop=scroll
}
function enlarge(ids,back){
  show(`<div class="row"><h2>${ids.length>1?"Compare":"Photograph"}</h2><span class="space"></span>${btn(back?"back":"close",back?"Back to library":"Close")}</div><div class="large">${ids.map(id=>`<figure>${photo(id)}<figcaption>${esc(db.image(id).filename)} · ${db.image(id).aesthetics?.score??"–"} / 100</figcaption></figure>`).join("")}</div>`)
}
async function act(a,v){
  if(locked)return;
  const p=selected(), id=p?.ids[index];
  if(a==="ready"||a==="open"){
    const input=await send(a);if(!input)return;
    const next=new Collection(input);
    await send("accept");
    db=next;previewVersion++;postFilter="unposted";current=null;index=0;render();
    if(!input.analysis.posts)notify("Imported existing work. Save to create project.json.");
    return
  }
  if(!db)return;
  switch(a){
    case "undo":case "redo":db.history(a==="undo");break;
    case "refresh":{
      locked=true;document.body.inert=true;head();
      refreshProgress(0,db.images.size);
      let result;
      try{result=await send("refresh")}
      finally{
        $("#refresh").textContent="Refresh previews";
        locked=false;document.body.inert=false;head();
      }
      applyRefresh(result);return
    }
    case "save":
      locked=true;document.body.inert=true;head();
      try{
        await send("save",{data:db.data()});db.saved=JSON.stringify(db.state);db.lastKey="";
        notify("Saved project.json")
      }finally{locked=false;document.body.inert=false;head()}
      return;
    case "post":current=v;index=0;break;
    case "filter":
      postFilter=v;
      $(".list").scrollTop=0;
      break;
    case "sort":sorting=sorting==="original"?"score":"original";break;
    case "library":case "new":mode=a;subset="all";picked.clear();library();return;
    case "libsort":sortLibrary=!sortLibrary;library();return;
    case "subset":subset=v;library();return;
    case "pick":picked.has(v)?picked.delete(v):picked.add(v);library();return;
    case "back":library();return;
    case "compare":enlarge([...picked],true);return;
    case "similar":enlarge([id,related(id)],false);return;
    case "zoom":enlarge([id],false);return;
    case "close":modal.close();return;
    case "add":case "create":case "libexclude":case "restore":{
      const target=a==="create"?"new":a==="add"?current:null;
      const result=db.move([...picked],target,undefined,a==="libexclude");
      if(result)current=result;
      if(a==="create"&&postFilter==="posted")postFilter="unposted";
      index=0;modal.close();break
    }
    case "thumb":index=Number(v);stage();return;
    case "next":case "prev":index=(index+p.ids.length+(a==="next"?1:-1))%p.ids.length;stage();return;
    case "cover":case "left":case "right":{
      const dest=a==="cover"?0:index+(a==="right"?1:-1);
      db.move([id],current,dest);index=dest;break
    }
    case "split":current=db.move([id],"new");index=0;break;
    case "remove":case "exclude":db.move([id],null,undefined,a==="exclude");break;
    case "delete":
      show(`<h2>Delete this post?</h2><p>Its photographs will return to the unassigned library. Originals stay untouched.</p><div class="row">${btn("close","Cancel")}${btn("confirmDelete","Delete post","","danger")}</div>`,true);return;
    case "confirmDelete":db.move(p.ids,null);modal.close();break;
    case "merge":
      show(`<h2>Merge into this post</h2><p>Choose another post to append. Keep the current caption and check it against the combined photos.</p><select id="mergeId">${mergeOptions(p).map(x=>`<option value="${esc(x.id)}">${esc(title(x))} · ${x.ids.length}</option>`).join("")}</select><p class="row">${btn("close","Cancel")}${btn("confirmMerge","Merge","","primary")}</p>`,true);return;
    case "confirmMerge":db.move(db.post($("#mergeId").value).ids,current);modal.close();break;
    case "removeTag":db.field(p,"hashtags",tags(p.hashtags).filter(t=>t!==v).join(" "));break;
    case "searchPlace":return searchPlaces();
    case "usePlace":
      db.field(p,"location",v);
      $("#location").value=v;$("#places").textContent="";
      details();head();return;
    case "preview":
      show(`<h2>Post preview</h2><p class="muted">${esc(p.location)}</p><div class="strip">${p.ids.map(i=>'<div class="thumb">'+photo(i)+'</div>').join("")}</div><p>${esc(p.caption).replaceAll("\n","<br>")}</p><p class="green">${esc(tags(p.hashtags).map(t=>"#"+t).join(" "))}</p>${btn("close","Close")}`,true);return;
  }
  render()
}
function run(a,id){act(a,id).catch(e=>notify(e.message||String(e)))}
document.addEventListener("click",e=>{
  const button=e.target.closest("[data-act]");
  if(button)run(button.dataset.act,button.dataset.id);
  else if(e.target.matches(".stage img"))run("zoom")
});
document.addEventListener("input",e=>{
  if(!e.target.dataset.field)return;
  const p=selected();
  if(e.target.id==="location"){searchNumber++;$("#places").textContent=""}
  db.field(p,e.target.dataset.field,e.target.value);
  const row=$(".post.active");
  if(row){row.querySelector("b").textContent=title(p);row.querySelector("strong")?.remove()}
  details();head();updateCounts()
});
document.addEventListener("focusout",()=>{if(db)db.lastKey=""});
document.addEventListener("keydown",e=>{
  if(modal.open||locked)return;
  if(e.target.id==="location"&&!e.target.readOnly&&!e.isComposing){
    if(e.key==="Enter"){e.preventDefault();run("searchPlace");return}
    if(e.key==="Escape"){searchNumber++;$("#places").textContent="";return}
  }
  if(e.metaKey){
    const a=({s:"save",o:"open",z:e.shiftKey?"redo":"undo"})[e.key.toLowerCase()];
    if(a){e.preventDefault();run(a)}
  }else if(!e.target.matches("input,textarea,select")&&selected()&&["ArrowRight","ArrowLeft"].includes(e.key)){
    e.preventDefault();run(e.key==="ArrowRight"?"next":"prev")
  }
});
document.addEventListener("dragstart",e=>{
  drag=e.target.closest("[data-photo]")?.dataset.photo;
  if(drag){e.dataTransfer.effectAllowed="move";e.dataTransfer.setData("text/plain",drag)}
});
document.addEventListener("dragover",e=>{
  const t=e.target.closest("[data-index],[data-target]");
  if(drag&&t){e.preventDefault();t.classList.add("drop")}
});
document.addEventListener("dragleave",e=>e.target.closest(".drop")?.classList.remove("drop"));
document.addEventListener("dragend",()=>{drag=null;document.querySelectorAll(".drop").forEach(t=>t.classList.remove("drop"))});
document.addEventListener("drop",e=>{
  e.preventDefault();
  const t=e.target.closest("[data-index],[data-target]");
  if(!drag||!t)return;
  const dest=t.dataset.target||current;
  try{
    db.move([drag],dest,t.hasAttribute("data-index")?Number(t.dataset.index):undefined);
    current=dest;index=selected().ids.indexOf(drag);render()
  }catch(error){notify(error.message)}
});
head();run("ready");
