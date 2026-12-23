'use strict';
'require baseclass';
'require poll';
'require rpc';

const object = 'podkop.subscription-dashboard';
const status = rpc.declare({object, method:'status'});
const select = rpc.declare({object, method:'select', params:['id','revision']});
const release = rpc.declare({object, method:'auto'});
const refresh = rpc.declare({object, method:'refresh'});
const refreshText = {
    queued:'Обновление поставлено в очередь.',
    running:'Загружаю подписку…',
    updated:'Список серверов обновлён.',
    unchanged:'Подписка уже актуальна.',
    failed:'Не удалось скачать подписку. Проверьте адрес и соединение.',
    invalid:'Ошибка формата или проверки конфигураций.',
    offline:'Нет доступных серверов. Выполнен откат.',
    conflict:'Настройки изменились во время обновления. Проверьте список.',
    rollback_failed:'Не удалось восстановить службу. Проверьте журнал Podkop.'
};

function render() {
    const root = E('div',{class:'cbi-section', hidden:''});
    const message = E('p',{role:'status'});
    const content = E('div');
    const expanded=new Set();
    let loading = false;
    let actionMessage = '';
    root.append(E('h3',{},'Серверы подписки'),message,content);
    async function run(action) {
        if (loading) return;
        loading = true;
        message.textContent = 'Выполняю…';
        try {
            const result = await action();
            actionMessage = result.ok ? '' : result.error === 'busy'
                ? 'Podkop занят. Повторите через несколько секунд.'
                : 'Действие не выполнено. Проверьте, что Podkop запущен.';
        } catch (_) {
            actionMessage = 'Не удалось связаться с OpenWrt.';
        } finally {
            loading = false;
        }
        await update();
    }

    function button(label, action, disabled) {
        const node = E('button',{type:'button',class:'cbi-button cbi-button-action',click:()=>run(action)},label);
        node.disabled = Boolean(disabled);
        return node;
    }

    async function update() {
        if (!root.isConnected) { poll.remove(update); return; }
        if (loading || document.hidden || !root.parentElement?.offsetParent) return;
        const s = await status().catch(()=>null);
        if (loading || !root.isConnected) return;
        if (!s || s.error) {
            root.hidden=false;
            content.replaceChildren();
            message.textContent='Данные недоступны. Повторяю запрос к OpenWrt…';
            return;
        }
        root.hidden = !s.enabled;
        if (!s.enabled) return;
        const busy = ['queued','running'].includes(s.refresh);
        message.textContent = actionMessage || refreshText[s.refresh] || '';
        const rows = s.labels.map((label,i)=>{
            const id = i+1, current = s.current === 'main-'+id+'-out', pinned = s.pin === id;
            try { label=decodeURIComponent(label); } catch (_) {}
            const result = s.results.find(r=>r.id===id);
            const samples=result?.history||[];
            const monitored=s.checked.includes(String(id))||(current&&s.emergency&&!s.pin);
            const latency=!monitored?'Выключен':!samples.length?'Ожидает замера':
                result.ms==null?'Нет ответа':result.ms+' мс';
            const history=E('details',{},[
                E('summary',{},samples.length?result.availability+'% · '+samples.length+' зам.':'—'),
                ...samples.slice().reverse().map(x=>E('div',{style:'white-space:nowrap'},
                    new Date(x.ts*1000).toLocaleTimeString()+' · '+(x.ms==null?'Ошибка':x.ms+' мс')))
            ]);
            history.open=expanded.has(id);
            history.addEventListener('toggle',()=>{if(history.isConnected) history.open?expanded.add(id):expanded.delete(id);});
            return E('tr',{class:'tr'},[
                E('td',{class:'td'},label || 'Сервер '+id),
                E('td',{class:'td'},latency),
                E('td',{class:'td'},result?.mean==null?'—':result.mean+' ± '+result.jitter+' мс'),
                E('td',{class:'td'},history),
                E('td',{class:'td'}, [pinned?'Закреплён':current?'Активен':'', ' ',
                    button('Выбрать',()=>select(String(id),s.revision),busy||pinned||!s.current)])
            ]);
        });
        content.replaceChildren(
            E('p',{},[
                button('Обновить подписку', refresh, busy||!s.has_url), ' ',
                button(s.fastest?'Вернуть автовыбор':'Снять закрепление', release, busy||!s.pin)
            ]),
            E('p',{},'Расширение '+(s.version||'')+' · Последний замер: '+(s.measured?new Date(s.measured*1000).toLocaleString():'—')+' · Последний успешный: '+(s.successful?new Date(s.successful*1000).toLocaleString():'—')),
            E('p',{},(s.emergency&&!s.pin?'Аварийное переключение включено. Ошибок подряд — '+s.failures+'. ':'')+
                (s.switched?'Последнее автопереключение — '+new Date(s.switched*1000).toLocaleString():'') ),
            E('div',{style:'overflow-x:auto'},E('table',{class:'table'},[
                E('tr',{class:'tr table-titles'},['Сервер','Задержка HTTPS','Среднее ± разброс','Успешность и история','Выбор'].map(t=>E('th',{class:'th'},t))),
                ...rows
            ])),
            E('p',{},s.pin?'Выбранный сервер закреплён. Автопинг продолжает работать.'
                : s.fastest?(s.stable?'Выбор по стабильности за последние 10 замеров.':'Выбор по последней задержке HTTPS.'):s.emergency?'Автопереход только при отказе.':'Сервер выбирается вручную.')
        );
    }
    // The form renders this node before inserting it in the document.
    setTimeout(()=>{if(root.isConnected){poll.add(update,10); update();}},500);
    return root;
}

return baseclass.extend({render});
