'use strict';
'require rpc';
'require ui';
'require form';
'require baseclass';
'require view.podkop.main as main';

const fetchList = rpc.declare({object:'podkop.subscription', method:'fetch', params:['url']});

const preview = rpc.declare({object:'podkop.subscription', method:'preview', params:['text']});

function decode64(s) {
    const bytes = atob(s.replace(/\s/g,'').replace(/-/g,'+').replace(/_/g,'/'));
    return new TextDecoder('utf-8',{fatal:true}).decode(Uint8Array.from(bytes,c=>c.charCodeAt(0)));
}

function normalize(line) {
    const pos = line.indexOf('#');
    let body = pos < 0 ? line : line.slice(0,pos);
    let name = pos < 0 ? '' : line.slice(pos+1);
    try { name = decodeURIComponent(name); } catch (_) {}
    name = name.replace(/[\x00-\x1f\x7f<>]/g,'').slice(0,100);
    if (!/^(vless|trojan|ss):\/\//.test(body) || /[\s<>"'\\\x00-\x1f]/.test(body) ||
        /%(00|0a|0d)/i.test(body) || body.length>12000) throw Error();
    if (body.startsWith('ss://')) {
        let raw = body.slice(5);
        if (!raw.includes('@')) raw = decode64(raw);
        const at = raw.lastIndexOf('@');
        if (at<1) throw Error();
        let auth = raw.slice(0,at);
        if (!auth.includes(':')) auth = decode64(auth);
        if (!/^[\w-]+:.+/.test(auth)) throw Error();
        body = 'ss://'+btoa(Array.from(new TextEncoder().encode(auth),b=>String.fromCharCode(b)).join(''))+'@'+raw.slice(at+1);
    }
    if (/[\s<>"'\\\x00-\x1f]/.test(body)) throw Error();
    const u = new URL(body);
    if (!u.hostname || !u.port || !u.username || !/^[a-z0-9.-]+$/i.test(u.hostname)) throw Error();
    const p = u.searchParams;
    if (u.protocol==='vless:') {
        if (!p.has('type')) p.set('type','tcp');
        if (!p.has('security')) p.set('security','none');
        if (p.get('security')==='reality' && !p.has('fp')) p.set('fp','chrome');
        body=u.href;
    }
    for (const [k,v] of p) if (/^pqv$/i.test(k) || (/^(type|network|transport)$/i.test(k) && /^(xhttp|splithttp)$/i.test(v))) throw Error();
    if (p.has('extra')) JSON.parse(p.get('extra'));
    if (!main.validateProxyUrl(body).valid) throw Error();
    const kind = [u.protocol.slice(0,-1),p.get('security'),p.get('type')].filter(Boolean).join(' · ').toUpperCase();
    return {link:body+(name?'#'+encodeURIComponent(name):''),name:name||u.hostname,kind};
}

function parse(text) {
    text=text.trim();
    if(text.length>524288) throw Error();
    if(!text.includes('://')) text=decode64(text);
    const rows=[], seen=new Set();
    let skipped=0, duplicates=0;
    for(const line of text.split(/\r?\n/).map(x=>x.trim())) {
        if (!line || line.startsWith('#')) continue;
        try {
            const row=normalize(line), key=row.link.split('#')[0];
            if (seen.has(key)) { duplicates++; continue; }
            seen.add(key); rows.push(row);
        } catch (_) { skipped++; }
    }
    return {rows,skipped,duplicates};
}

function attach(section,mode) {
    attachServiceRestart(section);
    mode.value('subscription','Подписка');
    const renderMode=mode.renderWidget;
    mode.renderWidget=function(id,...args) {
        const node=renderMode.call(this,id,...args);
        if(id!=='main') node.querySelector('option[value="subscription"]')?.remove();
        return node;
    };
    const dep={connection_type:'proxy',proxy_config_type:'subscription'};
    const option=(kind,key,title,help)=>{
        const o=section.option(kind,key,title,help);
        o.depends(dep);
        return o;
    };
    const source=option(form.Value,'sub_url','Ссылка на подписку',
        'Прямая HTTPS-ссылка сохраняется в OpenWrt. Для импорта без ссылки оставьте поле пустым и вставьте текст ниже.');
    source.password=true;
    source.placeholder='https://…';
    source.validate=(id,v)=>!v || /^https:\/\/[^\s#]+$/.test(v) || 'Нужна прямая ссылка HTTPS.';
    const manual=option(form.TextValue,'_subscription_source','Разовый импорт',
        'Список ссылок или Base64. При ручном импорте очистите адрес и отключите обновление.');
    manual.rows=2;
    manual.write=manual.remove=function(){};
    const interval=(key,title,values,def,help)=>{
        const o=option(form.ListValue,key,title,help);
        for(const [k,v] of values) o.value(String(k),v);
        o.default=def; o.rmempty=false;
        return o;
    };
    interval('sub_refresh','Обновлять подписку',[[0,'Вручную'],[15,'Каждые 15 минут'],[30,'Каждые 30 минут'],[60,'Каждый час'],[180,'Каждые 3 часа'],[360,'Каждые 6 часов'],[720,'Каждые 12 часов'],[1440,'Раз в сутки']],'0');
    interval('sub_new','Новые серверы при обновлении',[
        ['inherit','По исходному выбору при импорте'],
        ['skip','Не добавлять'],
        ['add','Добавлять без автопинга'],
        ['ping','Добавлять с автопингом и допускать к автовыбору']
    ],'inherit','По исходному выбору новые серверы добавляются без галочки только при полном импорте. Оба режима добавления включают все отсутствующие записи провайдера, в том числе ранее удалённые. Галочки существующих записей сохраняются. Для фоновой загрузки задайте период обновления.');
    interval('sub_interval','Автопинг',[[1,'Каждую минуту'],[3,'Каждые 3 минуты'],[5,'Каждые 5 минут'],[10,'Каждые 10 минут'],[30,'Каждые 30 минут'],[60,'Каждый час']],'5','Проверяются только отмеченные серверы. Аварийный режим дополнительно проверяет активный сервер.');
    interval('sub_parallel','Одновременных проверок',[[1,'1'],[2,'2'],[3,'3'],[4,'4'],[6,'6']],'3','Для маломощного роутера выберите 1 или 2.');
    const failover=option(form.Flag,'sub_failover','Аварийное переключение','Проверять активный сервер каждые 15 секунд, даже без галочки. После трёх ошибок подряд выбрать доступный отмеченный резерв. Ручное закрепление блокирует переключение.');
    failover.default='0'; failover.rmempty=false;
    const fastest=option(form.Flag,'sub_fastest','Использовать самый быстрый сервер',
        'Сравнивать отмеченные серверы при полном замере. Между обычными переключениями должно пройти пять минут.');
    fastest.default='0'; fastest.rmempty=false;
    interval('sub_rank','Критерий выбора',[['fast','Последняя задержка'],['stable','Стабильность за 10 замеров']],'fast','При оценке стабильности учитываются средняя задержка, разброс и доля ошибок. Применяется к автовыбору и аварийному резерву.');
    const margin=option(form.Value,'sub_margin','Порог переключения, мс','Смена доступного сервера происходит при выигрыше от указанного числа миллисекунд. 0 отключает порог.');
    margin.default='30'; margin.datatype='range(0,5000)'; margin.rmempty=false;
    const panel=option(form.DummyValue,'_subscription_panel','Серверы подписки');
    let items=[], loaded='', all=false, redraw;
    const data=section.map.data;
    const get=key=>data.get('podkop','main',key);
    const set=(key,v)=>data.set('podkop','main',key,v);
    const field=key=>section.getUIElement('main',key);
    const val=key=>String(field(key)?.getValue()??'');
    const array=v=>Array.isArray(v)?v:v?[v]:[];
    const identity=link=>link.split('#')[0];
    const label=link=>{
        try { const r=normalize(link);return r.name+' · '+r.kind; }
        catch(_){return 'Сохранённая конфигурация';}
    };
    const indices=key=>String(get(key)||'').split(',');
    panel.renderWidget=function(id) {
        if(id!=='main') return E('div');
        const type=get('proxy_config_type');
        const saved=type==='subscription';
        loaded=saved?(get('sub_url')||''):'';
        all=saved && get('sub_all')==='1';
        const links=type==='url'?array(get('proxy_string')):array(get('selector_proxy_links'));
        items=links.map((link,i)=>({link,ping:saved&&indices('sub_ping').includes(String(i+1)),
            pin:!saved||indices('sub_keep').includes(String(i+1))}));
        const list=E('div',{style:'max-height:24em;overflow:auto'});
        const status=E('p',{role:'status'});
        const make=(title,fn)=>E('button',{type:'button',class:'btn cbi-button',click:fn},title);
        redraw=()=>{
            list.replaceChildren();
            for(const row of items){
                const box=E('input',{type:'checkbox',change:ev=>{row.ping=ev.target.checked;}});
                box.checked=!!row.ping;
                list.appendChild(E('div',{style:'display:flex;align-items:center;gap:1em;padding:.5em 0;border-bottom:1px solid #8884'},[
                    E('label',{style:'flex:1;overflow-wrap:anywhere'},[box,document.createTextNode(' '+label(row.link)+(row.pin?' (добавлен вручную)':''))]),
                    make('Убрать',()=>{items=items.filter(x=>x!==row);all=false;redraw();})
                ]));
            }
            status.textContent=items.length?'Серверов: '+items.length+'. Галочка включает автопинг.':'Загрузите серверы перед сохранением.';
        };
        const load=make('Загрузить подписку',async()=>{
            const url=val('sub_url').trim(), raw=val('_subscription_source').trim();
            if(Boolean(url)===Boolean(raw)){ status.textContent='Укажите либо HTTPS-ссылку, либо текст.';return; }
            load.disabled=true; status.textContent='Загрузка…';
            try {
                const reply=url?await fetchList(url):null;
                const result=await preview(url?decode64(reply.data):raw);
                result.rows=result.links.map(link=>{
                    const u=new URL(link);
                    const kind=[u.protocol.slice(0,-1),u.searchParams.get('security'),u.searchParams.get('type')].filter(Boolean).join(' · ').toUpperCase();
                    return {link,kind,name:decodeURIComponent(u.hash.slice(1))||u.hostname};
                });
                if(!result.rows.length) throw Error();
                const choices=E('div',{style:'max-height:42vh;overflow:auto'});
                const hint=E('p',{role:'status'});
                const replace=E('input',{type:'checkbox'});
                replace.checked=items.some(x=>!x.pin);
                for(const [i,row] of result.rows.entries()) {
                    const old=items.find(r=>identity(r.link)===identity(row.link));
                    row.use=E('input',{type:'checkbox'});
                    const policy=val('sub_new')||'inherit';
                    const addNew=policy==='ping'||policy==='add'||(policy==='inherit'&&all);
                    row.use.checked=i<64 && (!loaded||loaded!==url||addNew||!!old);
                    row.check=E('input',{type:'checkbox'});row.check.checked=old?!!old.ping:policy==='ping'&&row.use.checked;
                    row.check.addEventListener('change',()=>{if(row.check.checked) row.use.checked=true;});
                    choices.appendChild(E('div',{style:'display:flex;gap:1em;padding:.5em 0;border-bottom:1px solid #8884'},[
                        E('label',{style:'flex:1;overflow-wrap:anywhere'},[row.use,document.createTextNode(' '+row.name+' · '+row.kind)]),
                        E('label',{},[row.check,' Автопинг'])
                    ]));
                }
                const insert=make('Импортировать',()=>{
                    const rows=result.rows.filter(x=>x.use.checked);
                    if(!rows.length){hint.textContent='Выберите серверы.';return;}
                    const merged=new Map();
                    if(!replace.checked) for(const x of items) merged.set(identity(x.link),{...x,pin:true});
                    for(const r of rows) merged.set(identity(r.link),{link:r.link,ping:r.check.checked,pin:false});
                    const next=Array.from(merged.values());
                    if(next.length>64||new TextEncoder().encode(next.map(x=>x.link).join(' ')).length>56000){
                        hint.textContent='Максимум 64 записи и 56 КБ. Сократите выбор.';return;
                    }
                    items=next;loaded=url;all=rows.length===result.rows.length;
                    field('_subscription_source').setValue('');
                    ui.hideModal();redraw();
                    status.textContent+=' Нажмите «Сохранить и применить».';
                });
                ui.showModal('Импорт подписки',[
                    E('p',{},'Слева выберите серверы для импорта, справа — для проверки задержки. Пропущено: '+result.skipped+', дубли: '+result.duplicates+'.'),
                    choices,E('label',{},[replace,' Заменить текущий список']),hint,
                    E('div',{class:'right'},[make('Отмена',()=>ui.hideModal()),' ',insert])
                ]);
                redraw();
            } catch(_){ status.textContent='Не удалось загрузить список. Проверьте адрес и формат. Текущий список сохранён.'; }
            finally { load.disabled=false; }
        });
        redraw();
        return E('div',{},[load,status,list,make('Отметить все',()=>{items.forEach(x=>x.ping=true);redraw();}),
            ' ',make('Снять все',()=>{items.forEach(x=>x.ping=false);redraw();})]);
    };
    const parseMode=mode.parse;
    mode.parse=function(id) {
        if(id==='main' && this.isActive(id) && this.formvalue(id)==='subscription') {
            if(!items.length||val('sub_url')!==loaded||val('_subscription_source').trim())
                return Promise.reject(new Error('Сначала загрузите подписку и импортируйте серверы.'));
            if(val('sub_refresh')!=='0' && !loaded) return Promise.reject(new Error('Для обновления нужна HTTPS-ссылка.'));
            if((val('sub_fastest')==='1'||val('sub_failover')==='1')&&!items.some(x=>x.ping)) return Promise.reject(new Error('Отметьте хотя бы один сервер для автопинга.'));
            const ids=k=>items.map((x,i)=>x[k]?i+1:null).filter(Boolean).join(',')||'0';
            set('selector_proxy_links',items.map(x=>x.link));
            set('sub_ping',ids('ping'));set('sub_keep',ids('pin'));set('sub_all',all?'1':'0');
        }
        return parseMode.call(this,id);
    };
}
function attachServiceRestart(section) {
    function mainOnly(option) {
        const render = option.render;
        const parse = option.parse;
        option.render = function(id, ...args) {
            return id === 'main' ? render.call(this,id,...args) : Promise.resolve(E('span'));
        };
        option.parse = function(id) {
            return id === 'main' ? parse.call(this,id) : Promise.resolve();
        };
        return option;
    }

    const frequency = mainOnly(section.option(form.ListValue,'service_restart','Автоперезапуск Podkop'));
    frequency.value('off','Выключен');
    frequency.value('daily','Каждый день');
    frequency.value('weekly','Каждую неделю');
    frequency.default='off';
    frequency.rmempty=false;

    const time = mainOnly(section.option(form.Value,'service_restart_time','Время перезапуска',
        'Укажите время в формате ЧЧ:ММ. Используется часовой пояс OpenWrt. Перезапуск кратковременно прерывает соединения Podkop.'));
    time.depends('service_restart','daily');
    time.depends('service_restart','weekly');
    time.default='04:00';
    time.rmempty=false;
    time.retain=true;
    time.validate=(id,value)=>/^([01][0-9]|2[0-3]):[0-5][0-9]$/.test(value) || 'Введите время от 00:00 до 23:59.';

    const day = mainOnly(section.option(form.ListValue,'service_restart_day','День недели'));
    const days=['Воскресенье','Понедельник','Вторник','Среда','Четверг','Пятница','Суббота'];
    for (const [index,label] of days.entries()) day.value(String(index),label);
    day.depends('service_restart','weekly');
    day.default='1';
    day.rmempty=false;
    day.retain=true;
}
return baseclass.extend({attach,parse});
