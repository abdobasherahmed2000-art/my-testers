/* Runs inside UPA's own page and calls the site's own request function: the login, its token and the encryption stay the site's
   business, and nothing here reads or keeps a password. Every call from the app is its own global script. */
(function () {
  if (window.UPA) return;
  const UPA = window.UPA = {}, ops = {};
  const LATE = 'UPA اتأخر في الرد، فما بعتش حاجة';
  let seq = 0, send = null, at = null;
  const code = f => Function.prototype.toString.call(f);

  // Found by what it does: its name and its module's number change with every release of the site.
  function find() {
    if (send) return send;
    const chunks = window.webpackChunkupa_suite;
    let req = null;
    if (chunks) chunks.push([[Symbol('upa')], {}, r => { req = r; }]);
    for (const id of Object.keys((req && req.m) || {})) {
      if (!code(req.m[id]).includes('Server Error(1)')) continue;
      const mod = req(id);
      const all = Object.keys(mod).map(k => mod[k]).filter(f => typeof f === 'function');
      send = all.find(f => code(f).includes('Server Error(1)') && !/signal|axiosConfig/.test(code(f))) || null;
      at = all.find(f => !f.length && code(f).includes('current_route')) || null;
      if (send) return send;
    }
    return null;
  }

  UPA.page = () => JSON.stringify({ login: !!document.querySelector('input[type=password]'), ready: !!find(), hash: location.hash, user: (document.querySelector('input[name=username]') || {}).value || '' });
  // As a keyboard would: the site's forms hear of nothing else.
  const put = (e, text) => {
    Object.getOwnPropertyDescriptor(HTMLInputElement.prototype, 'value').set.call(e, text);
    return e.dispatchEvent(new Event('input', { bubbles: true }));
  };
  // false = the page has no such box.
  UPA.type = (box, text) => {
    const e = document.querySelector(box);
    return !!e && put(e, text);
  };
  UPA.go = path => { location.hash = '#' + path; };
  // The site lays its tables out for 1400 pixels at least.
  UPA.wide = () => {
    let m = document.querySelector('meta[name=viewport]');
    if (!m) { m = document.createElement('meta'); m.name = 'viewport'; document.head.appendChild(m); }
    m.content = 'width=1400';
  };

  // The site shows an account only its own pages, and tells the server from which page each request comes. So what changes something
  // is done here only for an account that has the page that does it there, and leaves from that page.
  const from = async (f, page) => {
    const r = await f('/config/admin_get_all_user_pages', {}), mine = r && r.success && Array.isArray(r.data) ? r.data : null;
    if (!mine) throw 'ما قدرتش أعرف صفحات الحساب ده على UPA، فما بعتش حاجة';
    if (!mine.some(p => p && p.route === page)) throw 'الحساب ده مالوش الصفحة اللي بتعمل كده على UPA، فما بعتش حاجة';
    UPA.go(page);
    for (let i = 0; i < 20 && !(at && (at().route || {}).pathname === page); i++) await new Promise(r => setTimeout(r, 100));
  };

  const done = (id, ok, data, length, error) => { ops[id] = { state: 'done', ok, data, length, error }; };
  const word = (...es) => [...new Set(es.map(e => (typeof e === 'string' ? e : (e && e.message) || (e ? JSON.stringify(e) : ''))).filter(Boolean))].join(' · ').slice(0, 300) || 'no_answer';
  const job = () => { const id = 'u' + (++seq); delete ops['u' + (seq - 40)]; ops[id] = { state: 'pending' }; return id; };

  // [keep]: the only fields of each row the app needs; [page]: the site's page that does this change, none for a read.
  // The answer is asked for with poll, and again if it was lost on its way.
  UPA.start = (service, params, keep, page) => {
    const id = job(), f = find(), t = Date.now();
    if (!f) { done(id, false, null, 0, 'no_function'); return id; }
    Promise.resolve().then(() => page && from(f, page)).then(() => {
      // The app may call a write «not done» two minutes after this start: nothing leaves so late that it could still be on its way then.
      if (page && Date.now() - t > 30000) throw LATE;
      return f(service, params);
    }).then(r => {
      const ok = !!(r && r.success), data = r && r.data !== undefined ? r.data : null;
      const cut = keep && Array.isArray(data) ? data.map(x => Object.fromEntries(keep.filter(k => x && x[k] !== undefined).map(k => [k, x[k]]))) : data;
      done(id, ok, cut, Number((((r && r.meta) || [])[0] || {}).length) || 0, ok ? '' : word(r && r.errorMsg, r && r.error));
    }).catch(e => done(id, false, null, 0, word(e)));
    return id;
  };
  UPA.poll = id => JSON.stringify(ops[id] || { state: 'lost' });

  // ---- «الرصيد الافتتاحي»: only the site's own windows add it. He opens them with the admin's two codes, then the filling and the
  // pressing are done for him. Whatever is not as he saw it stops it, and nothing is sent before the last of the four questions.
  const run = work => { const id = job(); work().then(d => done(id, true, d, 0, ''), e => done(id, false, null, 0, word(e))); return id; };
  const nap = ms => new Promise(r => setTimeout(r, ms));
  const until = async (f, ms) => { for (let t = 0; t <= ms; t += 50) { const v = f(); if (v) return v; await nap(50); } return null; };
  const text = e => ((e && e.textContent) || '').replace(/\s+/g, ' ').trim();
  const all = (q, e) => [...(e || document).querySelectorAll(q)];
  const button = (e, s) => all('button', e).find(b => text(b) === s);
  const title = w => text(w && w.querySelector('.k-window-title'));
  const win = s => all('.k-window').filter(w => title(w).startsWith(s)).pop();
  const asked = () => text(document.querySelector('.swal2-popup .swal2-title'));
  const answer = yes => { const b = document.querySelector('.swal2-popup .swal2-' + (yes ? 'confirm' : 'cancel')); if (b) b.click(); };
  const ADD = 'إضافة صنف للرصيد :: ', FORM = 'إضافة الصنف (';
  const steps = store => { const w = win(ADD); if (!w || UPA.where() !== store) throw 'النافذة المفتوحة على الموقع مش بتاعة المخزن ده'; return w; };

  // The yellow button of [store], and the store's name as its windows carry it. The blue button beside it confirms the month's matching.
  UPA.door = store => run(async () => {
    const stores = () => all('tr').filter(t => !t.closest('.k-window') && button(t, 'محتويات المخزن')), row = () => stores().find(t => text(t.cells[0]) === String(store));
    if (all('.k-window').length) { UPA.go('/inventory/Receive'); await until(() => !all('.k-window').length, 5000); } // what an earlier try left open goes with its page
    UPA.go('/inventory/inventories');
    if (!await until(() => stores().length, 20000)) throw 'صفحة الأرصدة ما فتحتش';
    for (let i = 1, p; !row() && (p = all('.k-pager-numbers button')[i]); i++) { p.click(); await until(row, 4000); }
    const r = row(), b = r && button(r, 'إضافة أصناف رصيد صفرى');
    if (!b) throw 'المخزن ده مالوش زرار «إضافة أصناف رصيد صفرى» على UPA';
    const name = text(r.cells[1]);
    b.click();
    if (!await until(() => document.querySelector('#user_pin'), 8000)) throw 'نافذة «التحقق» ما فتحتش';
    return name;
  });
  // 'pin': waiting for his codes; the store's name: past them; '': he closed it.
  UPA.where = () => (document.querySelector('#user_pin') ? 'pin' : title(win(ADD)).slice(ADD.length));

  // The admin's two codes into the window «التحقق», and its Ok. A wrong one leaves the window open for the next.
  UPA.codes = (fixed, changing) => run(async () => {
    const pin = document.querySelector('#user_pin'), w = pin && pin.closest('.k-window');
    if (!w) throw 'نافذة «التحقق» مش مفتوحة';
    put(pin, fixed); put(w.querySelector('#pin_code'), changing); await nap(200);
    button(w, 'Ok').click();
    const end = await until(() => asked() || (UPA.where() !== 'pin' && UPA.where() && 'in'), 20000);
    if (end !== 'in') { answer(true); throw end ? 'UPA رفض الكودين («' + end + '»). راجع الكود الثابت، واكتب المتغير الجديد' : LATE; }
    return UPA.where();
  });

  const choose = async (f, id, s) => {
    const e = f.querySelector('#' + id);
    (e.closest('.k-combobox') || e.parentElement).querySelector('button.k-input-button').click();
    const li = await until(() => all('.k-list-item').find(x => text(x) === s), 5000);
    if (li) li.click();
    if (!li || !await until(() => e.value === s, 2000)) throw 'مفيش «' + s + '» في اختيارات UPA';
  };
  const has = (cells, gtin) => cells.some(c => /^\d+$/.test(c) && c.replace(/^0+/, '') === gtin.replace(/^0+/, '')); // UPA has one pack with and without a zero before it
  const add = async (w, x) => {
    if (w.querySelector('#department_id_ctrl').value !== 'أدوية') await choose(w, 'department_id_ctrl', 'أدوية'); // the site does not search before «نوع الصنف»
    put(w.querySelector('#gtin'), x.gtin); await nap(100);
    button(w, 'بحث').click();
    const cells = t => [...t.cells].map(text);
    const found = await until(() => { const r = all('tbody tr', w).filter(t => t.cells.length > 3); return r.length && r.every(t => has(cells(t), x.gtin)) && r; }, 20000);
    const r = (found || []).find(t => cells(t)[0] === x.supply); // the same pack is there without a supply number too, and lands with the number zero
    if (!r) throw 'الباركود ده مش على UPA برقم إمداد ' + x.supply;
    button(r, 'إضافة').click();
    const f = await until(() => win(FORM), 8000);
    if (!f) throw 'نافذة الصنف ما فتحتش';
    await nap(500);
    await choose(f, 'is_imported_ctrl', x.origin); await choose(f, 'fk_dosageform_ctrl', x.form);
    const box = n => f.querySelector('#' + n) || f.querySelector('[name=' + n + ']');
    const values = { batchnumber: x.batch, mandate: x.made, expdate: x.exp, forcedprice: x.price, pharmaprice: x.price, unit_price: x.price, tax_percent: '0', itemCountPerUnit: '1', mainQtyByUnit: String(x.qty) };
    for (const n of Object.keys(values)) { put(box(n), values[n]); await nap(100); }
    await nap(400);
    const num = n => Number(box(n).value.replace(/,/g, ''));
    if (num('totalQtyByUnit') !== x.qty) throw 'الكمية طلعت ' + box('totalQtyByUnit').value + ' على الموقع بدل ' + x.qty;
    // The forced and the pharmacy price stay the official ones where the site knows them: only the tender price is ours.
    for (const n of Object.keys(values)) if (!/^(forced|pharma)price$/.test(n) && box(n).value !== values[n] && num(n) !== Number(values[n])) throw 'الموقع ما خدش «' + values[n] + '»';
    const cost = num('total_price');
    button(f, 'إضافة الصنف للمراجعة').click();
    let q = await until(asked, 8000);
    if (q === 'تأكيد تكلفة الصنف') { answer(true); q = await until(() => asked() !== 'تأكيد تكلفة الصنف' && asked(), 8000); }
    if (!(q || '').startsWith('تمت الإضافة')) throw q || 'الصنف ما اتضافش للمراجعة';
    answer(true); await until(() => !asked(), 3000);
    return cost;
  };
  const back = async () => { const f = win(FORM), b = f && button(f, 'رجوع'); if (b) { b.click(); await until(() => !win(FORM), 5000); } };
  // Everything up to the site's own second step, «مراجعة». Its answer is the total cost.
  UPA.fill = (store, items) => run(async () => {
    const w = steps(store), listed = () => all('.k-step-text', w).map(text).find(s => s.startsWith('مراجعة'));
    if (!await until(() => listed() === 'مراجعة ( 0 ) صنف', 3000)) throw 'النافذة فيها أصناف قديمة. اقفلها وابدأ من الأول';
    let cost = 0;
    for (const x of items) { try { cost += await add(w, x); } catch (e) { throw x.name + ': ' + word(e); } finally { await back(); } }
    button(w, 'التالى').click();
    // The last search is still on the page for a moment, and may have as many rows.
    const same = r => r.length === items.length && items.every(x => r.some(c => has(c, x.gtin) && c.includes(x.batch) && c.some(s => s.replace(/,/g, '') === String(x.qty))));
    if (!await until(() => same(all('tbody tr', w).map(t => [...t.cells].map(text))), 8000)) throw 'المراجعة على الموقع مش زي اللي هنا';
    return String(Math.round(cost * 100) / 100);
  });
  // The one step that changes something.
  UPA.approve = (store, count, cost) => run(async () => {
    const t = Date.now(), w = steps(store);
    if (all('tbody tr', w).length !== count) throw 'عدد الأصناف في المراجعة مش ' + count + '، فما بعتش حاجة';
    button(w, 'التالى').click();
    const go = await until(() => button(w, 'موافقة وإضافة للعهدة'), 5000);
    if (!go) throw 'زرار الموافقة ما ظهرش، فما بعتش حاجة';
    go.click();
    const four = ['إضافة الأصناف إلى العهدة', 'تأكيد إضافة إلى العهدة', 'تأكيد نهائى', 'إجمالى التكلفة'];
    const stop = why => { answer(false); throw why + '، فما بعتش حاجة'; };
    for (let i = 0; i < 4; i++) {
      const q = await until(() => asked() !== four[i - 1] && asked(), 8000);
      if (q !== four[i]) stop(q ? 'UPA سأل «' + q + '»' : 'UPA ما سألش «' + four[i] + '»');
      if (i === 3) {
        const said = text(document.querySelector('.swal2-popup .swal2-html-container')), number = r => Number(((r.exec(said) || [])[1] || 'x').replace(/,/g, ''));
        if (!(Math.abs(number(/تقريبا ([\d.,]+)/) - cost) < 0.05)) stop('إجمالي التكلفة على الموقع مش ' + cost);
        if (number(/الأصناف : (\d+)/) !== count) stop('عدد الأصناف على الموقع مش ' + count);
        if (Date.now() - t > 30000) stop(LATE.split('،')[0]);
      }
      await nap(300); answer(true);
    }
    const last = await until(() => asked() !== four[3] && asked(), 45000);
    if (!last) throw 'timeout';
    if (!last.startsWith('تمت الإضافة')) throw 'timeout · ' + last; // it says the same when only the answer was lost: the balance tells
    answer(true); await until(() => !asked(), 3000); // the window starts over, for the store's next items
    return last;
  });
})();
