"use strict";
const copy = value => JSON.parse(JSON.stringify(value));
function requireThat(value, message) { if (!value) throw new Error(message); }
function tags(value) {
  return [...new Set(value.split(/[\s,]+/).map(x=>x.replace(/^#+/,"")).filter(Boolean))];
}
const placeKeys=["name","landmark","city","region","country"];
function placeName(place) {
  if(typeof place==="string")return place;
  return placeKeys.map(k=>place?.[k]).find(v=>v?.trim())||"";
}
class Collection {
  constructor(input) {
    const {analysis:a, draft:d}=input;
    this.id=a.project_id;
    this.name=input.project;
    this.images=new Map(a.images.map(i=>[i.id,i]));
    this.missing=new Set(input.missing);
    this.noPreview=new Set(input.noPreview);
    this.past=[]; this.future=[];
    this.state={posts:[],excluded:[],known:[]};
    if (d) {
      requireThat(d.project_id===this.id && d.schema_version==="1.0", "Draft belongs to another project or version.");
      this.state=copy({posts:d.posts,excluded:d.excluded,known:d.known});
      this.check();
    }
    const known=new Set(this.state.known);
    this.added=0;
    for(const i of a.images) if(!known.has(i.id)) {
      if(i.excluded) this.state.excluded.push(i.id);
      this.state.known.push(i.id);
      this.added++;
    }
    for(const p of a.posts??a.suggested_posts) {
      const ids=p.image_ids.filter(id=>!known.has(id) && !this.image(id).excluded);
      if(!ids.length) continue;
      const place=p.location||{};
      const post=this.make(ids,p.id);
      Object.assign(post,{posted:p.posted,title:p.title||"",caption:p.caption||"",hashtags:(p.hashtags||[]).join(" "),
        location:placeName(place),originalPlace:placeName(place)?place:null,
        stale:ids.length!==p.image_ids.length});
      this.state.posts.push(post);
    }
    this.check();
    for(const p of this.posts){
      if(p.posted===undefined)p.posted=false;
      requireThat(typeof p.posted==="boolean","Post field posted must be a boolean.");
      delete p.status;
      if(p.location===undefined){
        const legacy=Object.fromEntries(placeKeys.filter(k=>p[k]).map(k=>[k,p[k]]));
        p.location=placeName(legacy);
        p.originalPlace=p.location?legacy:null;
      }
    }
    this.saved=a.posts ? JSON.stringify(this.state) : "";
  }
  image(id){const i=this.images.get(id);requireThat(i,"An image referenced by the post is missing from the project.");return i;}
  make(ids,id) {
    return {id:id||Array.from(crypto.getRandomValues(new Uint8Array(16)),b=>b.toString(16).padStart(2,"0")).join(""),ids,posted:false,title:"",caption:"",hashtags:"",location:"",stale:false};
  }
  get posts(){return this.state.posts}
  get dirty(){return this.saved!==JSON.stringify(this.state)}
  get unassigned(){const used=new Set([...this.state.excluded,...this.posts.flatMap(p=>p.ids)]);return this.state.known.filter(id=>!used.has(id))}
  post(id){return this.posts.find(p=>p.id===id)}
  owner(id){return this.posts.find(p=>p.ids.includes(id))}
  score(p){
    const scores=p.ids.map(id=>this.image(id).aesthetics?.score);
    return scores.length && scores.every(Number.isFinite) ? Math.round(scores.reduce((a,b)=>a+b)/scores.length*10)/10 : null;
  }
  check() {
    const seen=new Set(), posts=new Set(),known=new Set(this.state.known);
    for(const id of known)this.image(id);
    const visit=id=>{requireThat(known.has(id)&&!seen.has(id),"An image is unknown or assigned twice.");seen.add(id)};
    this.state.excluded.forEach(visit);
    for(const p of this.posts) {
      requireThat(!posts.has(p.id)&&p.ids.length>0&&p.ids.length<=20,"Invalid post or repeated post ID.");
      posts.add(p.id); p.ids.forEach(visit);
    }
  }
  change(fn,key="") {
    const before=copy(this.state);
    try {fn();this.check()} catch(e){this.state=before;throw e}
    if(key===""||key!==this.lastKey)this.past.push(before);
    this.lastKey=key;
    if(this.past.length>80)this.past.shift();
    this.future=[];
  }
  history(back) {
    const from=back?this.past:this.future, to=back?this.future:this.past;
    if(from.length){to.push(this.state);this.state=from.pop()}
    this.lastKey="";
  }
  revise(p){p.stale=true}
  field(p,k,v) {
    requireThat(!p.posted && ["title","caption","hashtags","location"].includes(k),"This field is read-only.");
    this.change(()=>{
      p[k]=v;
      if(k==="location")p.stale=true;
      if(["caption","hashtags"].includes(k))p.stale=false;
    },p.id+"/"+k)
  }
  move(ids,target,index,exclude=false) {
    requireThat(ids.length,"Select at least one photo.");
    const chosen=new Set(ids);
    requireThat(!this.post(target)?.posted && !this.posts.some(p=>p.posted && p.ids.some(id=>chosen.has(id))),
      "Posted photos cannot be moved or changed.");
    this.change(()=>{
      const dest=this.post(target);
      for(const p of this.posts){
        if(p.ids.some(id=>chosen.has(id))){
          p.ids=p.ids.filter(id=>!chosen.has(id));this.revise(p);
        }
      }
      this.state.excluded=this.state.excluded.filter(id=>!chosen.has(id));
      if(exclude)this.state.excluded.push(...ids);
      else if(target==="new"){
        const post=this.make([...ids]);target=post.id;this.posts.push(post);
      } else if(dest) {
        dest.ids.splice(index??dest.ids.length,0,...ids);this.revise(dest);
      } else requireThat(!target,"Destination unavailable.");
      this.state.posts=this.posts.filter(p=>p.ids.length);
    });
    return target;
  }
  data() {
    this.check();
    return {project_id:this.id,excluded:this.state.excluded.slice(),unassigned:this.unassigned,posts:this.posts.map(p=>{
      const name=p.location.trim();
      const location=!name?null:name===placeName(p.originalPlace)?p.originalPlace:{name};
      return {id:p.id,posted:p.posted,image_ids:p.ids.slice(),title:p.title,type:p.ids.length===1?"single":"carousel",
        location,caption:p.caption,hashtags:tags(p.hashtags),
        average_score:this.score(p),caption_pending:!p.caption.trim()};
    })};
  }
}
