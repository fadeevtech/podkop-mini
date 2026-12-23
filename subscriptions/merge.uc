'use strict';
import { cursor } from 'uci';
import { readfile } from 'fs';
import { urldecode, urlencode } from 'luci.http';

// Operate on a private staging copy. Never write the active configuration here.
let dir=ARGV[0];
if(!dir || !length(dir)) die('missing staging directory');
let preview=dir=='--preview';
function decode(s) {
    s=replace(replace(replace(s,/[[:space:]]/g,''),/-/g,'+'),/_/g,'/');
    while(length(s)%4) s+='=';
    return b64dec(s);
}
function parse(line) {
    let chunks=split(line,'#'), body=chunks[0];
    if(!match(body,/^(ss|trojan|vless):\/\//)) return null;
    if(substr(body,0,5)=='ss://'){
        let auth=substr(body,5);
        if(index(auth,'@')<0) auth=decode(auth);
        if(!auth) return null;
        let at=rindex(auth,'@');
        if(at<1) return null;
        let user=substr(auth,0,at);
        if(index(user,':')<0) user=decode(user);
        if(!user || !match(user,/^[a-zA-Z0-9_-]+:.+/)) return null;
        body='ss://'+b64enc(user)+substr(auth,at);
    }
    if(!body || length(body)>12000 || match(body,/[[:space:][:cntrl:]<>"']|%(00|0a|0d)/i) || index(body,'\\')>=0) return null;
    let m=match(body,/^(ss|trojan|vless):\/\/[^@]+@([a-z0-9.-]+):([0-9]+)([\/?].*)?$/i);
    if(!m || int(m[3])<1 || int(m[3])>65535) return null;
    if(m[1]=='vless') {
        for(let param in ['type=tcp','security=none','fp=chrome']) {
            let k=split(param,'=')[0];
            if(k=='fp' && !match(body,/[?&]security=reality(&|$)/)) continue;
            if(!match(body,regexp('[?&]'+k+'='))) body+=(index(body,'?')<0?'?':'&')+param;
        }
    }
    for(let pair in split(substr(body,index(body,'?')+1),'&')) {
        let kv=split(lc(urldecode(pair)),'=');
        if(kv[0]=='pqv' || (index(['type','network','transport'],kv[0])>=0 && index(['xhttp','splithttp'],kv[1])>=0)) return null;
    }
    let extra=match(body,/[?&]extra=([^&]*)/);
    if(extra) json(urldecode(extra[1]));
    let label=chunks[1]?urlencode(replace(urldecode(join('#',slice(chunks,1))),/[[:cntrl:]<>]/g,'')):'';
    return body+(label?'#'+label:'');
}
function key(link){return split(link,'#')[0];}
function label(link){let a=split(link,'#');return a[1]?split(link,':')[0]+'#'+urldecode(a[1]):'';}
let text=trim(readfile(preview?'/dev/stdin':dir+'/feed')||'');
if(!length(text)||length(text)>524288) die('bad size');
if(index(text,'://')<0) text=decode(text);
if(!text) die('invalid data');
let skipped=0, duplicates=0, incoming=[], names={}, direct={};
for(let line in split(text,'\n')){
    line=trim(line);
    if(!line||substr(line,0,1)=='#') continue;
    let link=null;
    try { link=parse(line); } catch(e) {}
    if(!link){skipped++;continue;}
    if(direct[key(link)]){duplicates++;continue;}
    direct[key(link)]=link;
    let name=label(link);
    if(name) names[name]=names[name]?'ambiguous':link;
    push(incoming,link);
}
if(!length(incoming)) die('empty feed');
if(preview){ print(sprintf('%J',{links:incoming,skipped,duplicates})); exit(0); }
let c=cursor(dir,dir+'/delta');
let cfg=c.get_all('podkop','main');
if(cfg.proxy_config_type!='subscription') die('inactive');
let previous=cfg.selector_proxy_links, pins=split(cfg.sub_keep||'0',','), checked=split(cfg.sub_ping||'0',',');
let oldnames={}, newpin=0;
// Local entries do not participate in provider-side name matching.
for(let i=0;i<length(previous);i++) {
    if(index(pins,''+(i+1))>=0) continue;
    let name=label(previous[i]);
    if(name) oldnames[name]=(oldnames[name]||0)+1;
}
let next=[], selected=[], keep=[], used={}, matched=0;
function add(link,pin,ping){
    if(used[key(link)]) return;
    used[key(link)]=true;
    push(next,link);
    if(pin) push(keep,length(next));
    if(ping) push(selected,length(next));
}
for(let i=0;i<length(previous);i++) {
    let old=previous[i], pinned=index(pins,''+(i+1))>=0;
    let updated=pinned?old:(direct[key(old)]||(oldnames[label(old)]==1?names[label(old)]:null));
    if(!updated||updated=='ambiguous') continue;
    if(!pinned) matched++;
    if(i+1==int(ARGV[1]||'0')) newpin=index(next,updated)>=0?index(next,updated)+1:length(next)+1;
    add(updated,pinned,index(checked,''+(i+1))>=0);
}
let policy=cfg.sub_new||'inherit';
let includeNew=policy=='ping'||policy=='add'||(policy=='inherit'&&cfg.sub_all=='1');
if(includeNew) for(let link in incoming) add(link,false,policy=='ping');
if(!matched && !includeNew) die('no matching entries');
if(!length(next)||length(next)>64||length(join(' ',next))>56000) die('size limit');
if((cfg.sub_fastest=='1'||cfg.sub_failover=='1')&&!length(selected)) die('no candidates');
if(join('\n',next)==join('\n',previous)) exit(0);
c.set('podkop','main','selector_proxy_links',next);
c.set('podkop','main','sub_ping',length(selected)?join(',',selected):'0');
c.set('podkop','main','sub_keep',length(keep)?join(',',keep):'0');
if(!c.commit('podkop')) die('commit failed');
print('changed:',newpin);
