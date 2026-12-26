/* SMC Helper production script. Injected RAW (no wrapper) with evaluateJavascript(smcJs, null)
   on every onPageFinished. It defines ONE global namespace: window.SMC.
   Every public function returns a plain string (JSON.stringify(...)) so Kotlin can read it
   from the evaluateJavascript callback. Long operations return an operation id and are polled
   with SMC.poll(id). No JavaScript bridge is used anywhere. */
(function () {
  'use strict';
  if (window.SMC && window.SMC.version === 9) return;
  const SMC = { version: 9, ops: {}, seq: 0 };
  window.SMC = SMC;

  // ---------- helpers ----------
  const clean = s => String(s == null ? '' : s).replace(/\s+/g, ' ').trim();
  const tx = e => (e ? (e.innerText || e.textContent || '') : '');
  const vis = e => !!e && !!(e.offsetWidth || e.offsetHeight || (e.getClientRects && e.getClientRects().length));
  const all = (sel, root) => Array.from((root || document).querySelectorAll(sel));
  const AR = '٠١٢٣٤٥٦٧٨٩', FA = '۰۱۲۳۴۵۶۷۸۹';
  // ASCII-digit rule: everything typed into the site (codes, numbers, dates, notes, invoice title)
  const ascii = v => String(v == null ? '' : v)
    .replace(/[٠-٩]/g, d => String(AR.indexOf(d)))
    .replace(/[۰-۹]/g, d => String(FA.indexOf(d)))
    .replace(/[\u200E\u200F\u202A-\u202E\u2066-\u2069\u0640]/g, '');
  const first = sels => { for (const s of [].concat(sels)) { try { const e = document.querySelector(s); if (e) return e; } catch (_) {} } return null; };
  const credentialText = (v, trim) => {
    const s = String(v == null ? '' : v).replace(/[\u200B\u200C\u200D\u200E\u200F\u202A-\u202E\u2066-\u2069\uFEFF\u0640]/g, '');
    return trim ? s.trim() : s;
  };
  const hasDigits5 = /[\d٠-٩۰-۹]{5,}/;
  SMC.ascii = ascii;

  function setValue(el, v) {
    const proto = el.tagName === 'TEXTAREA' ? HTMLTextAreaElement.prototype
      : el.tagName === 'SELECT' ? HTMLSelectElement.prototype : HTMLInputElement.prototype;
    const d = Object.getOwnPropertyDescriptor(proto, 'value');
    if (d && d.set) d.set.call(el, v); else el.value = v;
    // the site recalculates «الإجمالي» on key events (a hand-typed price saves; one set with input/change only saved 20)
    ['keydown', 'keypress', 'input', 'keyup', 'change'].forEach(t => el.dispatchEvent(
      t.startsWith('key') ? new KeyboardEvent(t, { bubbles: true, key: '0' }) : new Event(t, { bubbles: true })));
    el.dispatchEvent(new FocusEvent('blur')); el.dispatchEvent(new FocusEvent('focusout', { bubbles: true }));
    return String(el.value) === String(v);
  }
  const J = o => JSON.stringify(o);

  // ---------- page classification (positive markers, never "no login form = logged in") ----------
  SMC.classify = function () {
    // The live site returns the login page from /smc/Decrees when the session is
    // missing, but changes the form action to /smc/Home/Index. Detect the actual
    // username/password form instead of requiring one exact wrapper ID.
    const user = first(['#username', 'input[name="username"]', 'input[name="UserName"]']);
    const pass = first(['#password', 'input[name="password"]', 'input[name="Password"]']);
    const loginRoot = first(['#loginForm', 'form[action*="/smc"]']) || (pass && pass.form);
    const loginForm = !!user && !!pass && !!loginRoot;
    const otpInput = all('input').some(i => vis(i) && /otp|one-time|verification/i.test((i.id || '') + (i.name || '') + (i.getAttribute('autocomplete') || '')));
    let kind = 'unknown';
    if (document.getElementById('decreeTable')) kind = 'decree';
    // the live page builds requestTable only after the first search, so the form itself marks the search page
    else if (document.getElementById('searchBtn') && (document.getElementById('requestTable') || document.getElementById('decreeID'))) kind = 'search';
    else if (otpInput) kind = 'otp';
    else if (loginForm || (location.pathname.toLowerCase().endsWith('/decrees') && !!pass)) kind = 'login';
    const err = all('.alert-danger,.text-danger,.validation-summary-errors,.field-validation-error')
      .filter(vis).map(e => clean(tx(e))).filter(Boolean).join(' | ').slice(0, 200);
    return J({ kind, loginForm, otpInput, path: location.pathname, errorText: err });
  };

  // ---------- login ----------
  SMC.fillLogin = function (user, pass) {
    const u = first(['#username']), p = first(['#password']);
    const form = (first(['#loginForm']) && (first(['#loginForm']).tagName === 'FORM' ? first(['#loginForm']) : first(['#loginForm']).querySelector('form'))) || (p && p.form);
    // username: trim only. password: EXACTLY as typed (no trim, no normalization).
    const okU = u ? setValue(u, credentialText(user, true)) : false;
    const okP = p ? setValue(p, credentialText(pass, false)) : false;
    return J({ formFound: !!form, user: okU, pass: okP });
  };
  SMC.submitLogin = function () {
    const p = first(['#password']);
    const lf = first(['#loginForm']);
    const form = (lf && (lf.tagName === 'FORM' ? lf : lf.querySelector('form'))) || (p && p.form);
    if (!form) return J({ submitted: false, error: 'no_form' });
    const btn = form.querySelector('button[type=submit],input[type=submit]');
    try {
      // The live SMC page relies on the native submit-control path. Prefer the
      // same click a user makes in the browser; requestSubmit() bypasses the
      // control click event and produced a rejected login in WebView.
      if (btn) btn.click();
      else if (typeof form.requestSubmit === 'function') form.requestSubmit();
      else form.submit();
      return J({ submitted: true });
    } catch (e) { return J({ submitted: false, error: String(e) }); }
  };

  // ---------- generic async table watch ----------
  const tableSig = t => (t ? clean(tx(t.querySelector('tbody'))) : '');
  function parseRows(t) {
    const hi = {}, head = all('tr', t).find(tr => /المتبقي|رقم القرار/.test(tx(tr)) && !all('a', tr).length);
    if (head) Array.from(head.children).forEach((c, i) => { hi[clean(tx(c))] = i; });
    return all('tbody tr', t)
      .filter(r => r !== head && !r.classList.contains('child') && !r.querySelector('td.dataTables_empty'))
      .map(r => {
        const links = all('a', r).map(a => ({ text: clean(tx(a)), href: a.getAttribute('href') || '' }));
        const href = (links.find(l => /DecreeTreatmentProcedure\/Create\/\d+/.test(l.href)) || {}).href || '';
        // the decree number has no fixed length: its own column, else its link, else (a row without either) the usual 12 digits
        const own = hi['رقم القرار'] == null ? '' : (ascii(tx(r.children[hi['رقم القرار']] || {})).match(/\d+/) || [''])[0];
        const number = own || (href.match(/Create\/(\d+)/) || [])[1] || (ascii(clean(tx(r))).match(/\b20\d{10}\b/) || [''])[0];
        return {
          cells: Array.from(r.children).map(c => clean(tx(c))),
          number, decreeHref: href || (number ? '/smc/DecreeTreatmentProcedure/Create/' + number : ''),
          invoicesHref: (links.find(l => l.text === 'الفواتير') || {}).href || '',
          imageHref: (links.find(l => l.text === 'صورة القرار') || {}).href || '',
          cls: String(r.className || ''),
          // the search list's own «قيمة القرار» / «المتبقي»: the decree page's remaining does not drop after a dispense
          value: hi['قيمة القرار'] == null ? '' : num(clean(tx(r.children[hi['قيمة القرار']] || {}))),
          remaining: hi['المتبقي'] == null ? '' : num(clean(tx(r.children[hi['المتبقي']] || {})))
        };
      });
  }
  function watch(t, op, trigger, onDone) {
    const sig0 = tableSig(t);
    let drew = false;
    const jq = window.jQuery;
    const hasDT = !!(jq && jq.fn && jq.fn.dataTable);
    if (hasDT) jq(t).one('draw.dt', () => { drew = true; });
    trigger();
    const iv = setInterval(() => {
      const el = Date.now() - op.started;
      const procEl = document.getElementById((t.id || '') + '_processing');
      const processing = !!(procEl && vis(procEl));
      const changed = tableSig(t) !== sig0;
      const minWait = hasDT ? 400 : 2500;
      if (!processing && (drew || changed || el > minWait + 600) && el > 250) {
        clearInterval(iv); onDone();
      } else if (el > 25000) { clearInterval(iv); op.state = 'timeout'; }
    }, 150);
  }
  SMC.poll = function (id) {
    const op = SMC.ops[id];
    return J(op ? op : { state: 'error', error: 'unknown_op' });
  };
  const notifyPage = out => { try { if (window.SmcHelper && typeof window.SmcHelper.onPage === 'function') window.SmcHelper.onPage(J(out)); } catch (_) {} };
  const newOp = () => { const id = 'op' + (++SMC.seq); SMC.ops[id] = { state: 'pending', started: Date.now() }; return id; };

  // ---------- decree search (on /smc/Decrees) ----------
  SMC.startSearch = function (o) {
    const id = newOp(), op = SMC.ops[id];
    const t0 = document.getElementById('requestTable'), btn = first(['#searchBtn']);
    if (!btn) { op.state = 'error'; op.error = 'search_button_not_found'; return id; }
    const set = (sel, v) => { const e = first([sel]); return e ? setValue(e, v) : false; };
    op.filled = {
      number: set('#decreeID', ascii(o.number || '')),
      national: set('#NationalID', ascii(o.nationalId || '')),
      name: set('#PatientName', clean(o.name || '')),
      from: o.from ? set('#dateFrom', ascii(o.from)) : !!first(['#dateFrom']), to: o.to ? set('#dateTo', ascii(o.to)) : !!first(['#dateTo'])
    };
    // 3/12: the page opens with a default list (250 decrees); a slow search used to return that list or a half-drawn
    // row. With a number, wait for the row that carries it, or for the table's own «no data» row.
    const want = ascii(o.number || o.nationalId || '');
    // a decree number is looked for in the decree number only, never in the other numbers of the row
    const mine = t => parseRows(t).filter(r => !want || (o.number && r.number ? r.number : ascii(r.cells.join(' '))).includes(want));
    if (t0 && want) {
      let drew = false; const jq = window.jQuery;
      if (jq && jq.fn && jq.fn.dataTable) jq(t0).one('draw.dt', () => { drew = true; });
      const sig0 = tableSig(t0);
      btn.click();
      const iv = setInterval(() => {
        const t = document.getElementById('requestTable') || t0, el = Date.now() - op.started;
        const proc = document.getElementById('requestTable_processing');
        if (proc && vis(proc)) { if (el > 25000) { clearInterval(iv); op.state = 'timeout'; } return; }
        const rows = mine(t);
        const settled = drew || tableSig(t) !== sig0;
        // part of a number may fit the list that was there before the search: wait for the new one
        if (rows.length && rows.every(r => r.decreeHref) && (settled || rows.some(r => r.number === want))) { clearInterval(iv); op.rows = rows; op.state = 'done'; notifyPage({kind:'search', rows, filled:op.filled}); }
        else if (settled && el > 1500 && t.querySelector('td.dataTables_empty')) { clearInterval(iv); op.rows = []; op.state = 'done'; }
        else if (el > 25000) { clearInterval(iv); op.rows = rows; op.state = rows.length ? 'done' : 'timeout'; }
      }, 200);
    } else if (t0) {
      watch(t0, op, () => btn.click(), () => { op.rows = parseRows(t0); op.state = 'done'; notifyPage({kind:'search', rows:op.rows, filled:op.filled}); });
    } else {
      // The live page creates requestTable only after the search request.
      btn.click();
      const started = Date.now();
      const iv = setInterval(() => {
        const t = document.getElementById('requestTable');
        const late = Date.now() - started > 25000, rows = t ? mine(t) : [];
        if (t && !document.querySelector('#requestTable_processing[style*="display: block"]') && (rows.length || !want || late || t.querySelector('td.dataTables_empty'))) {
          clearInterval(iv); op.rows = rows; op.state = 'done'; notifyPage({kind:'search', rows:op.rows, filled:op.filled});
        } else if (late) {
          clearInterval(iv); op.state = 'timeout';
        }
      }, 150);
    }
    return id;
  };

  // ---------- decree page ----------
  const num = s => { const m = ascii(s).replace(/,/g, '').match(/-?\d+(\.\d+)?/); return m ? m[0] : ''; };
  const actionText = e => clean(tx(e) || e.value || e.getAttribute('aria-label') || '');
  // live 9/12 (screenshot): the column titles row and an empty row came back as two saved lines. A saved line
  // has an «تعديل»/«إلغاء» control, or at least data cells (td, no th) with text that is not an empty-table message.
  const savedRowControl = r => all('button,input[type=button],input[type=submit],a', r).some(e => /^(تعديل|[إا]لغاء)$/.test(actionText(e)));
  const savedTableRows = () => {
    const t = document.getElementById('decreeTreatmentProcTable');
    return t ? all('tbody tr', t).filter(r => {
      const text = clean(tx(r));
      if (/قيمة القرار|إجمالي تكلفة|المتبقي/.test(text)) return false;
      if (savedRowControl(r)) return true;
      return !r.querySelector('th') && !r.querySelector('td.dataTables_empty') && text !== '' && !/لا توجد|لا يوجد|No data/i.test(text);
    }) : [];
  };
  // S5 reads the saved table and uses the row's own site cancel control. It
  // never invents IDs and never calls an unverified delete endpoint.
  SMC.readSavedLines = function () {
    const t = document.getElementById('decreeTreatmentProcTable');
    if (!t) return J({ present: false, rows: [] });
    const rows = savedTableRows().map((r, index) => {
      const controls = all('button,input[type=button],input[type=submit],a', r);
      const cancel = controls.find(e => /^[إا]لغاء$/.test(actionText(e)));
      const edit = controls.find(e => actionText(e) === 'تعديل');
      return { index, cells: Array.from(r.children).map(c => clean(tx(c))), cancelAvailable: !!cancel, editAvailable: !!edit, editHref: edit ? (edit.getAttribute('href') || '') : '' };
    });
    return J({ present: true, count: rows.length, rows });
  };
  SMC.cancelSavedLine = function (index) {
    const n = Number(index), row = savedTableRows()[n];
    if (!row) return J({ clicked: false, index: n, error: 'saved_line_not_found' });
    const cancel = all('button,input[type=button],input[type=submit],a', row).find(e => /^[إا]لغاء$/.test(actionText(e)));
    if (!cancel) return J({ clicked: false, index: n, error: 'cancel_control_not_found' });
    cancel.click(); return J({ clicked: true, index: n });
  };
  SMC.readCancelForm = function () {
    const id = document.getElementById('DecTreatProcId'), receipt = document.getElementById('ReceiptId'), reason = document.getElementById('DecTreatProcCancelReason');
    return J({ present: !!(id && receipt && reason), treatmentId: id ? id.value : '', receiptId: receipt ? receipt.value : '', reason: reason && reason.options[reason.selectedIndex] ? reason.options[reason.selectedIndex].text : '' });
  };
  SMC.fillCancelReason = function (label) {
    const e = document.getElementById('DecTreatProcCancelReason');
    if (!e) return J({ ok: false, error: 'cancel_reason_not_found' });
    const wanted = clean(label || 'خطأ أثناء التسجيل'), option = Array.from(e.options).find(o => clean(o.text) === wanted);
    if (!option) return J({ ok: false, error: 'cancel_reason_option_not_found', reason: wanted });
    e.value = option.value; e.dispatchEvent(new Event('input', { bubbles: true })); e.dispatchEvent(new Event('change', { bubbles: true }));
    return J({ ok: true, reason: clean(e.options[e.selectedIndex].text), value: e.value });
  };
  SMC.saveCancel = function () {
    const b = document.getElementById('btn_save');
    if (!b) return J({ clicked: false, error: 'cancel_save_button_not_found' });
    b.click(); return J({ clicked: true });
  };
  // Editing a saved line of an invoice (logs 3/12): monthly invoices «تعديل» → Create/<decree>?ReceiptId=<r> →
  // the row's «تعديل» (openEditModal) → #DRUGUNITS, #DECTREATPROCHOSCOST → #EditModalBtnSave (page reloads).
  SMC.editSavedLine = function (index) {
    const row = savedTableRows()[Number(index)];
    const edit = row && all('button,input[type=button],a', row).find(e => actionText(e) === 'تعديل');
    if (!edit) return J({ clicked: false, error: row ? 'edit_control_not_found' : 'saved_line_not_found' });
    edit.click(); return J({ clicked: true });
  };
  // the modal also has #EXECUTIONDATE (date) and textarea#NOTES (logs: notes edited after saving)
  const editEls = () => ['DRUGUNITS', 'DECTREATPROCHOSCOST', 'EXECUTIONDATE', 'NOTES'].map(i => document.getElementById(i));
  SMC.readEditForm = function () {
    const [q, c, d, n] = editEls();
    return J({ present: vis(q) && vis(c), qty: q ? q.value : '', total: c ? c.value : '', date: d ? d.value : '', notes: n ? n.value : '', hasDate: !!d, hasNotes: !!n });
  };
  SMC.fillEditForm = function (p) {
    const [q, c, d, n] = editEls();
    if (!q || !c) return J({ ok: false, error: 'edit_form_not_found' });
    setValue(q, ascii(p.qty)); setValue(c, ascii(p.total));
    if (p.date != null && d) setValue(d, ascii(p.date));
    if (p.notes != null && n) setValue(n, p.notes);
    const ok = q.value === ascii(p.qty) && c.value === ascii(p.total) && (p.date == null || !d || d.value === ascii(p.date)) && (p.notes == null || !n || n.value === p.notes);
    return J({ ok, qty: q.value, total: c.value, date: d ? d.value : '' });
  };
  // the receipt page is a narrow sheet: zoom the viewport to the sheet so it fills the phone screen
  SMC.fitToContent = function () {
    let el = all('table').sort((a, b) => b.offsetWidth - a.offsetWidth)[0];
    if (!el) return J({ ok: false });
    while (el.parentElement && el.parentElement !== document.body && el.parentElement.offsetWidth < 1000) el = el.parentElement;
    const w = Math.max(320, Math.ceil(el.getBoundingClientRect().width) + 16);
    let m = document.querySelector('meta[name=viewport]');
    if (!m) { m = document.createElement('meta'); m.name = 'viewport'; document.head.appendChild(m); }
    m.content = 'width=' + w; el.scrollIntoView && el.scrollIntoView();
    return J({ ok: true, width: w });
  };
  SMC.saveEditForm = function () {
    const b = document.getElementById('EditModalBtnSave');
    if (!b) return J({ clicked: false, error: 'edit_save_not_found' });
    b.click(); return J({ clicked: true });
  };
  SMC.readDecree = function () {
    const val = id => { const e = document.getElementById(id); return e ? String(e.value) : ''; };
    const kv = {};
    const dt = document.getElementById('decreeTable');
    if (dt) {
      const cells = all('td,th', dt).map(c => clean(tx(c)));
      for (let i = 0; i < cells.length - 1; i++) if (/[:：]$/.test(cells[i])) kv[cells[i].replace(/[:：]$/, '')] = cells[i + 1];
    }
    const tt = document.getElementById('decreeTreatmentProcTable');
    const rows = tt ? all('tbody tr', tt).map(r => Array.from(r.children).map(c => clean(tx(c)))) : [];
    const amount = label => { const r = rows.find(x => x.some(c => c.indexOf(label) >= 0)); if (!r) return ''; const i = r.findIndex(c => c.indexOf(label) >= 0); return num(r.slice(i + 1).join(' ')); };
    const proc = document.getElementById('processingBtn'), stop = document.getElementById('stopProcessingBtn');
    const shown = e => !!e && vis(e) && !e.classList.contains('hidden');
    const body = clean(tx(document.body));
    // screenshot 15/12: a red line inside the decree table, «هذه الحالة متوفاة بتاريخ وفاة : 2/12/2026»
    const dead = ascii(body).match(/هذه\s+الحال[ةه]\s+متوفا?[ةهى](?:[^0-9]{0,40}(\d{1,4}[\/-]\d{1,2}[\/-]\d{1,4}))?/);
    return J({
      decreeId: val('DecreeId'), decreeDate: val('DecreeDate'), ssn: val('CitizenSSN'), name: val('CitizenName'),
      totalCost: val('DecreeTotalCost'), diagnosisCode: val('DiagnosisCode'), kv,
      started: shown(stop) && !shown(proc), startVisible: shown(proc), stopVisible: shown(stop),
      remaining: amount('المتبقي'), spent: amount('إجمالي تكلفة'), value: amount('قيمة القرار'),
      savedRows: savedTableRows().length,
      buttons: ['drugsBtn', 'proceduresBtn', 'monthlyRecieptsBtn'].map(i => ({ id: i, present: !!document.getElementById(i) })),
      // recorded 2/12: «إنتبه! توجد فاتورة معلقة» above the decree table
      pending: /توجد\s+فاتورة\s+معلقة/.test(body),
      deceased: !!dead, deathDate: (dead && dead[1]) || ''
    });
  };
  SMC.startProcessing = function () {
    const b = first(['#processingBtn']);
    if (!b || !vis(b)) return J({ clicked: false, error: 'processing_button_not_found' });
    b.click(); return J({ clicked: true });
  };
  SMC.openMonthlyInvoice = function () {
    const b = first(['#monthlyRecieptsBtn','#monthlyReceiptsBtn','a[href*="HospDecreeReceipts/Create"]']);
    if (!b) return J({ clicked: false, error: 'monthly_invoice_button_not_found' });
    b.click(); return J({ clicked: true });
  };
  SMC.addMonthlyInvoice = function () {
    const b = first(['#addBtn','#addInvoiceBtn','#addReceiptBtn','button[type="submit"],input[type="submit"]']);
    if (!b) return J({ clicked: false, error: 'invoice_add_button_not_found' });
    b.click(); return J({ clicked: true });
  };
  SMC.readSearchDefaults = function () {
    const f=first(['#dateFrom']), t=first(['#dateTo']);
    return J({ from:f ? f.value : '', to:t ? t.value : '', fromFound:!!f, toFound:!!t });
  };
  // invoices list page (#hospDecreeReceiptsTable): rows = number of invoices
  SMC.readInvoicesList = function () {
    const t = document.getElementById('hospDecreeReceiptsTable');
    if (!t) return J({ present: false });
    // an empty table can come as one colspan row («لا توجد بيانات») without .dataTables_empty: that is not an invoice
    const rows = all('tbody tr', t).filter(r => !r.querySelector('td.dataTables_empty') && r.children.length > 1 && !/لا توجد|لا يوجد|No data/i.test(clean(tx(r))));
    const hr = t.querySelector('thead tr') || t.querySelector('tr');
    return J({ present: true, count: rows.length, headers: hr ? Array.from(hr.children).map(c => clean(tx(c))) : [], rows: rows.map(r => ({
      cells: Array.from(r.children).map(c => clean(tx(c))),
      status: clean((Array.from(r.children).find(c => /حالة الفاتورة|معلق|معتمد/.test(clean(tx(c)))) || {}).textContent || ''),
      statusCode: (r.querySelector('input[name="item.RECEIPTSTATUS"],input.STATUSID') || {}).value || '',
      editHref: (all('a', r).find(a => clean(tx(a)) === 'تعديل') || {}).getAttribute ? (all('a', r).find(a => clean(tx(a)) === 'تعديل') || {}).getAttribute('href') || '' : '',
      links: all('a', r).map(a => ({ text: clean(tx(a)), href: a.getAttribute('href') || '' }))
    })) });
  };
  // Monthly invoice page (#hospDecreeReceiptTblId): preserve the site status
  // code (P/M1) and the official pending-receipt edit URL.
  SMC.readMonthlyInvoices = function () {
    const t = document.getElementById('hospDecreeReceiptTblId');
    if (!t) return J({ present: false, count: 0, rows: [] });
    const rows = all('tbody tr', t).filter(r => !r.querySelector('td.dataTables_empty'));
    const headerRow = t.querySelector('thead tr') || t.querySelector('tr');
    const headers = headerRow ? all('th', headerRow).map(th => clean(tx(th))) : [];
    const indexOf = re => headers.findIndex(h => re.test(h));
    const statusIndex = indexOf(/حالة الفاتورة/);
    return J({ present: true, count: rows.length, rows: rows.map(r => {
      const cells = Array.from(r.children).map(c => clean(tx(c)));
      const edit = all('a', r).find(a => clean(tx(a)) === 'تعديل');
      return {
        cells,
        status: statusIndex >= 0 ? (cells[statusIndex] || '') : (cells.find(c => /معلق|معتمد/.test(c)) || ''),
        statusCode: (r.querySelector('input[name="item.RECEIPTSTATUS"],input.STATUSID') || {}).value || '',
        editHref: edit ? (edit.getAttribute('href') || '') : ''
      };
    }) });
  };
  // After «اضافة فاتورة»: المستخدم opens the new receipt number in #hospDecreeReceiptTblId (/HospDecreeReceipts/Details/<id>).
  // Receipt ids only grow, so the newest is the largest.
  SMC.newestReceiptHref = function () {
    const t = document.getElementById('hospDecreeReceiptTblId');
    const hrefs = t ? all('a', t).map(a => a.getAttribute('href') || '').filter(h => /HospDecreeReceipts\/Details\/\d+/.test(h)) : [];
    const id = h => +h.match(/Details\/(\d+)/)[1];
    return J({ href: hrefs.sort((a, b) => id(b) - id(a))[0] || '' });
  };
  // Receipt details page: the first dispense date is read from the historical
  // invoice, not inferred from the decree issue date or from the current date.
  SMC.readInvoiceDetails = function () {
    // recorded 2/12 (Details/24061741): the header row («تاريخ الصـــــــرف», stretched with ـ) sits in the table's
    // own rows; the last row is «الاجمالــــي». Digits are Arabic-Indic.
    const body = clean(tx(document.body));
    const flat = s => clean(s).replace(/ـ/g, '');
    const asciiDigits = s => ascii(s).replace(/[^0-9]/g, '');
    const receiptMatch = body.match(/فاتورة\s+علاج\s+رقم\s*([٠-٩0-9]+)/);
    const dateMatch = body.match(/تاريخ\s+الفاتورة\s*([٠-٩0-9]{1,2}[-\/][٠-٩0-9]{1,2}[-\/][٠-٩0-9]{4})/);
    const durMatch = body.match(/مدة\s+القرار\s*([٠-٩0-9]+)/);
    const t = all('table').find(x => /تاريخ\s*الصرف/.test(flat(tx(x))));
    const trs = t ? all('tr', t) : [];
    const cellsOf = r => Array.from(r.children).map(c => flat(tx(c)));
    const hi = trs.findIndex(r => cellsOf(r).some(c => /تاريخ\s*الصرف/.test(c)));
    const headers = hi >= 0 ? cellsOf(trs[hi]) : [];
    const col = re => headers.findIndex(h => re.test(h));
    const dateIndex = col(/تاريخ\s*الصرف/), noteIndex = col(/ملاحظ/), nameIndex = col(/بيان/);
    const rows = trs.slice(hi + 1).map(cellsOf).filter(r => r.length > 1 && !/الاجمال|الإجمال/.test(r.join(' ')));
    const dates = rows.map(r => ascii(r[dateIndex] || '')).filter(Boolean);
    return J({ present: !!t, path: location.pathname, receiptNumber: receiptMatch ? asciiDigits(receiptMatch[1]) : '',
      invoiceDate: dateMatch ? ascii(dateMatch[1]) : '', durationDays: durMatch ? +asciiDigits(durMatch[1]) : 0,
      firstDispenseDate: dates[0] || '', dates,
      notes: rows.map(r => r[noteIndex] || '').filter(Boolean), names: rows.map(r => r[nameIndex] || ''),
      headers, rows: rows.map(cells => ({ cells })) });
  };
  // «تعديل عنوان الفاتورة» (recorded 29/11): #EditBtn onclick OpenModel('<receipt>','<title>') → #DecreeTitle → #saveBtn
  SMC.openTitleEdit = function (receiptId) {
    const b = all('button,a').find(x => (x.getAttribute('onclick') || '').indexOf("OpenModel('" + receiptId + "'") >= 0);
    if (!b) return J({ clicked: false, error: 'title_edit_not_found' });
    b.click(); return J({ clicked: true });
  };
  SMC.saveTitle = function (title) {
    const e = document.getElementById('DecreeTitle'), b = document.getElementById('saveBtn');
    if (!e || !b) return J({ ok: false, error: 'title_form_not_found' });
    setValue(e, title); b.click(); return J({ ok: true });
  };
  // monthly invoice page: #TITLE is prefilled with the patient name. Title is ASCII-digit only.
  SMC.setInvoiceTitle = function (title) {
    const e = first(['#TITLE']);
    return J({ found: !!e, ok: e ? setValue(e, ascii(title)) : false });
  };

  // ---------- drugs / procedures modals ----------
  const SCOPES = {
    drug: { code: '#drugCode', table: '#drugsEditableTable', add: '#addDrugBtn', save: '#finishDrugBtn', search: 'SearchDrugs', codeHeader: 'كود' },
    proc: { code: '#procCode', table: '#proceduresEditableTable', add: '#addProcBtn', save: '#finishProcedureBtn', search: 'SearchProcs', codeHeader: 'كود' },
    // المستلزمات الطبية (#itemsBtn) opens the same modal as إجراء طبي (recorded albumin session 3/12)
    item: { code: '#procCode', table: '#proceduresEditableTable', add: '#addProcBtn', save: '#finishProcedureBtn', search: 'SearchProcs', codeHeader: 'كود' },
    medicalTest: { code: '#testCode', table: '#medicalTestsEditableTable', add: '#addTestBtn', save: '#finishMedicalTestBtn', codeHeader: 'كود' },
    ray: { code: '#rayCode', table: '#medicalRaysEditableTable', add: null, addText: true, save: '#finishMedicalRayBtn', codeHeader: 'كود' },
    doctorService: { code: '#docCode', table: '#doctorServicesEditableTable', add: '#addDoctorServiceBtn', save: '#finishDoctorsServicesBtn', codeHeader: 'كود' }
  };
  const modalRoot = sc => { const c = first([sc.code]); return c ? (c.closest('.modal') || document) : null; };
  const headerIndex = t => {
    const m = {};
    all('thead th', t).forEach((th, i) => { const k = clean(tx(th)); if (k && !(k in m)) m[k] = i; });
    return m;
  };
  // Buttons on the decree page that open each modal.
  const OPENERS = { drug: ['#drugsBtn'], proc: ['#proceduresBtn'], item: ['#itemsBtn'] };
  const modalReady = sc => { const c = first([sc.code]); return !!c && vis(c) && !!first([sc.table]); };
  SMC.modalReady = function (scopeName) { const sc = SCOPES[scopeName]; return J({ ready: !!sc && modalReady(sc) }); };
  SMC.openModal = function (scopeName) {
    const sc = SCOPES[scopeName];
    if (!sc) return J({ clicked: false, error: 'unknown_scope' });
    if (modalReady(sc)) return J({ clicked: false, ready: true });
    const b = first(OPENERS[scopeName] || []);
    if (!b) return J({ clicked: false, error: 'modal_button_not_found' });
    b.click(); return J({ clicked: true, ready: modalReady(sc) });
  };
  // Monthly invoice title = the patient name the site prefills + the months ("11 و12و1").
  // Any months already typed at the end are replaced, so a retry never doubles them. The name never leaves the page.
  SMC.setInvoiceMonths = function (months) {
    const e = first(['#TITLE']);
    if (!e) return J({ found: false, ok: false });
    const base = ascii(e.value).replace(/(\s*\d+(\s*و\s*\d+)*)\s*$/, '').trim();
    const want = clean(base + ' ' + ascii(months));
    return J({ found: true, ok: setValue(e, want) && !!base });
  };
  SMC.entrySearch = function (scopeName, code) {
    const id = newOp(), op = SMC.ops[id], sc = SCOPES[scopeName];
    if (!sc) { op.state = 'error'; op.error = 'unknown_scope'; return id; }
    if (!modalReady(sc)) {
      // open the modal ourselves, then search once its code box shows up
      const b = first(OPENERS[scopeName] || []);
      if (!b) { op.state = 'error'; op.error = 'modal_not_ready'; return id; }
      b.click();
      const iv = setInterval(() => {
        if (modalReady(sc)) { clearInterval(iv); runEntrySearch(sc, scopeName, code, op); }
        else if (Date.now() - op.started > 8000) { clearInterval(iv); op.state = 'error'; op.error = 'modal_not_ready'; }
      }, 150);
      return id;
    }
    runEntrySearch(sc, scopeName, code, op);
    return id;
  };
  function runEntrySearch(sc, scopeName, code, op) {
    const root = modalRoot(sc), t = first([sc.table]);
    if (!root || !t) { op.state = 'error'; op.error = 'modal_not_ready'; return; }
    const input = first([sc.code]);
    const buttonLabel = b => clean([tx(b), b.value, b.getAttribute('title'), b.getAttribute('aria-label')].filter(Boolean).join(' '));
    const candidates = all('button,a,input[type=button],input[type=submit]', root).filter(vis);
    const btn = candidates.find(b => sc.search && new RegExp(sc.search + '\\s*\\(').test(b.getAttribute('onclick') || '')) ||
      candidates.find(b => /بحث|استعلام|search/i.test(buttonLabel(b)));
    if (!btn) { op.state = 'error'; op.error = 'search_button_not_found'; return; }
    op.filled = setValue(input, ascii(code));
    watch(t, op, () => btn.click(), () => {
      const h = headerIndex(t), ci = h[sc.codeHeader] == null ? 1 : h[sc.codeHeader];
      op.rows = parseRows(t).map(r => ({ code: r.cells[ci] || '', cells: r.cells }));
      op.state = 'done'; notifyPage({kind:'entry-search', scope:scopeName, rows:op.rows});
    });
  }
  SMC.entryFill = function (scopeName, p) {
    const sc = SCOPES[scopeName], t = sc && first([sc.table]);
    if (!t) return J({ ok: false, error: 'table_not_found' });
    const h = headerIndex(t), ci = h[sc.codeHeader] == null ? 1 : h[sc.codeHeader];
    const rows = all('tbody tr', t).filter(r => !r.classList.contains('child') && !r.querySelector('td.dataTables_empty'));
    const hit = rows.filter(r => clean(tx(r.children[ci])) === ascii(p.code));
    // procedures: code 2 (كشف) returns TWO rows (10 and 20 EGP). Caller passes pick:'first' to take the first one.
    if (hit.length === 0 || (hit.length > 1 && p.pick !== 'first')) return J({ ok: false, error: hit.length ? 'multiple_rows' : 'no_row', count: hit.length });
    // كشف (code 2) has two rows with different prices; the site saves the ROW's price, not the typed total.
    // So take the row whose own price equals total/qty; fall back to the first row.
    const unit = Number(ascii(p.total)) / (Number(ascii(p.qty)) || 1);
    const rowNums = r => all('td', r).map(c => clean(tx(c))).concat(all('input[type=number]', r).map(i => i.value)).map(Number).filter(n => !isNaN(n) && n > 0);
    const row = hit.find(r => rowNums(r).some(n => Math.abs(n - unit) < 0.001)) || hit[0];
    // the row's own checkbox (first cell) must be ticked, as المستخدم does by hand, or إضافة adds nothing
    const cb = row.querySelector('input.dt-checkboxes') || row.querySelector('input[type=checkbox]');
    if (cb && !tick(t, cb)) return J({ ok: false, error: 'not_checked' });
    // on a phone the table is "responsive": DataTables moves the hidden cells' real inputs into a child row
    // under the item when it is opened. Open it, then read the inputs from the row and its child row together.
    const child = () => { const ch = row.nextElementSibling; return ch && ch.classList.contains('child') ? ch : null; };
    const inScope = sel => all(sel, row).concat(child() ? all(sel, child()) : []);
    if (!inScope('input[type=date]').length || !inScope('textarea').length) {
      const ctl = row.querySelector('td.dtr-control,td.control,.dtr-control,span.dt-control');
      if (ctl && !child()) ctl.click();
    }
    const nums = inScope('input[type=number]'), dateEl = inScope('input[type=date]')[0], note = inScope('textarea')[0];
    const res = { ok: true, found: { checked: true, qty: !!nums[0], total: !!nums[1], date: !!dateEl, note: !!note }, read: {} };
    // procedures/supplies (logs): Quantity + ProcPrice (unit price, default 20 for كشف); «الإجمالي» is a computed cell.
    // drugs: the second number is the total.
    const unitPrice = nums[1] && nums[1].classList.contains('ProcPrice');
    const second = unitPrice ? String(+(unit.toFixed(4))) : ascii(p.total);
    if (nums[0]) setValue(nums[0], ascii(p.qty)); if (nums[1]) setValue(nums[1], second);
    if (dateEl) setValue(dateEl, ascii(p.dateISO)); if (note) setValue(note, ascii(p.note || ''));
    res.read = { qty: nums[0] ? nums[0].value : null, total: nums[1] ? nums[1].value : null, date: dateEl ? dateEl.value : null, noteLen: note ? note.value.length : null };
    res.ok = res.found.checked && res.found.qty && res.found.total && res.found.date && (p.note ? res.found.note : true) &&
      res.read.qty === ascii(p.qty) && res.read.total === second && res.read.date === ascii(p.dateISO);
    // the computed «الإجمالي» cell must show our total, or the site will save its own (كشف 20)
    const ti = h['الإجمالي'], tc = ti == null ? null : row.children[ti];
    const shown = tc && !tc.querySelector('input') ? Number(clean(tx(tc)).replace(/[^\d.]/g, '')) : NaN;
    res.read.shownTotal = isNaN(shown) ? null : shown;
    if (tc && clean(tx(tc)) && !isNaN(shown) && Math.abs(shown - Number(ascii(p.total))) > 0.005) { res.ok = false; res.error = 'total_not_updated'; }
    return J(res);
  };
  // Select through the jquery-datatables-checkboxes API when the site has it: a plain click on a
  // phone (responsive copy in the child row, or the td toggling the child row) is not counted by the plugin,
  // which then alerts «يجب إختيار إجراء طبى واحد على الأقل». Verified by the plugin's own selected count.
  function tick(t, cb) {
    const $ = window.jQuery;
    try {
      if ($ && $.fn.dataTable && $.fn.dataTable.isDataTable(t)) {
        const api = $(t).DataTable(), cell = api.cell(cb.closest('td'));
        if (cell.checkboxes) {
          cell.checkboxes.select(true);
          return api.column(cell.index().column).checkboxes.selected().count() > 0;
        }
      }
    } catch (_) {}
    if (!cb.checked) cb.click();
    return cb.checked;
  }
  // Desktop layout inside the phone: no responsive collapse, so the checkbox and inputs stay in their own row.
  SMC.forceDesktop = function () {
    let m = document.querySelector('meta[name=viewport]');
    if (!m) { m = document.createElement('meta'); m.name = 'viewport'; document.head.appendChild(m); }
    m.content = 'width=1280';
    try { const $ = window.jQuery; if ($ && $.fn.dataTable) $.fn.dataTable.tables({ visible: true, api: true }).columns.adjust().responsive.recalc(); } catch (_) {}
    return J({ ok: true });
  };
  SMC.entryAdd = function (scopeName) {
    const sc = SCOPES[scopeName];
    if (!sc) return J({ clicked: false, error: 'unknown_scope' });
    const b = sc.add ? first([sc.add]) : all('button,input[type=button],input[type=submit]').find(e => /^(?:\d+\s*)?إضافة$/.test(clean(tx(e) || e.value)));
    if (!b) return J({ clicked: false });
    const n = () => { const m = clean(tx(b)).match(/\d+/); return m ? +m[0] : null; };
    const before = n(); b.click();
    return J({ clicked: true, before, after: n() });
  };
  // The number on the إضافة button (badge) = rows added to the cart so far.
  SMC.entryCount = function (scopeName) {
    const sc = SCOPES[scopeName], b = sc && sc.add ? first([sc.add]) : null;
    const m = b ? clean(tx(b)).match(/\d+/) : null;
    return J({ count: m ? +m[0] : null });
  };
  // User-tap only: Kotlin calls this ONLY after the user pressed "حفظ في الموقع" and confirmed the summary.
  SMC.entrySave = function (scopeName) {
    const sc = SCOPES[scopeName], b = first([sc.save]);
    if (!b) return J({ clicked: false });
    b.click(); return J({ clicked: true });
  };

  // ---------- search result details (8/12) ----------
  // Each decree's own page, fetched in the background (GET, same session, no navigation): التشخيص, الإجراء, المدة.
  // At most 3 requests at a time, so the site is not flooded.
  SMC.peekDecrees = function (hrefs) {
    const id = newOp(), op = SMC.ops[id], list = [].concat(hrefs || []), out = new Array(list.length);
    let next = 0, running = 0;
    const read = (href, html) => {
      const doc = new DOMParser().parseFromString(html, 'text/html'), dt = doc.getElementById('decreeTable');
      if (!dt) return { href, error: doc.querySelector('#loginForm,input[name="password"]') ? 'login' : 'no_table' };
      const cells = Array.from(dt.querySelectorAll('td,th')).map(c => clean(c.textContent)), kv = {};
      for (let i = 0; i < cells.length - 1; i++) if (/[:：]$/.test(cells[i])) kv[cells[i].replace(/[:：]$/, '')] = cells[i + 1];
      return { href, diagnosis: kv['التشخيص'] || '', procedure: kv['الإجراء'] || '', duration: num(kv['المدة'] || ''),
        pending: /توجد\s+فاتورة\s+معلقة/.test(clean(doc.body ? doc.body.textContent : '')) };
    };
    const pump = () => {
      if (next >= list.length && running === 0) { op.filled = out; op.state = 'done'; return; }
      while (running < 3 && next < list.length) {
        const i = next++, href = list[i]; running++;
        fetch(href, { credentials: 'same-origin' }).then(r => r.text()).then(h => { out[i] = read(href, h); })
          .catch(() => { out[i] = { href, error: 'fetch' }; }).then(() => { running--; pump(); });
      }
    };
    pump();
    return id;
  };

  // ---------- sanitized diagnostic: structure only, never values ----------
  SMC.diagnostic = function (opts) {
    opts = opts || {};
    if (opts.expand) all('.dtr-control,td.control').forEach(c => { try { c.click(); } catch (_) {} });
    const safe = (t, n) => { t = clean(t); return (t.length > (n || 40) || hasDigits5.test(t)) ? '' : t; };
    // review P2-03: the value after «إسم المريض:» / «الرقم القومي:» and the «مرحباً <user>» greeting never leave the phone
    // «فاتورة» / «عنوان الفاتورة» is the invoice's title: the patient's name and the months
    const private_ = l => /(اسم|إسم)\s*المريض|الرقم القومي|اسم المستخدم|عنوان الفاتورة|^\s*(ال)?فاتورة\s*:/.test(l || '');
    const privateColumn = h => private_(h) || /^\s*(ال)?فاتورة\s*$/.test(h || '');
    // a button, link or list leaves the phone only when every word is one of the site's own; anything else may be a name
    const plainWord = w => w.replace(/[أإآ]/g, 'ا').replace(/ى/g, 'ي').replace(/ة/g, 'ه');
    const KNOWN = new Set(('بحث حفظ اضافة ضيف تعديل الغاء حذف مسح رجوع عودة اغلاق طباعة عرض تفاصيل التفاصيل اختر اختيار الكل تاكيد موافق نعم لا السابق التالي الاول الاخير تصدير تحديث دخول خروج تسجيل الخروج الدخول ' +
      'الرئيسية القرارات القرار قرار قرارات الفواتير فواتير فاتورة الفاتورة عنوان شهرية الشهرية صورة رقم نوع حالة تاريخ جاري التنفيذ بدء ايقاف صرف دواء ادوية الادوية اجراء الاجراء اجراءات الاجراءات طبي طبية الطبية المستلزمات مستلزمات ' +
      'تحليل تحاليل التحاليل اشعة الاشعة طبيب الاطباء خدمات معلق معتمد مغلق مفتوح نفقة دولة الدولة تامين صحي خطا اثناء التسجيل لم يتم الصرف سبب من الى في على و').split(' ').map(plainWord));
    const safeText = t => { t = clean(t); const words = t.replace(/[0-9٠-٩]+|[^\p{L}\s]/gu, ' ').split(/\s+/).filter(Boolean); return words.every(w => KNOWN.has(plainWord(w))) ? safe(t) : '•••'; };
    const esc = v => String(v).replace(/([\\.#:[\],=])/g, '\\$1');
    const labelFor = e => { const id=e.id ? document.querySelector('label[for="'+esc(e.id)+'"]') : null; if(id) return safe(tx(id)); const p=e.closest('td,fieldset,.form-group,.modal,form'); const l=p&&p.querySelector('label'); return l ? safe(tx(l)) : ''; };
    const selector = e => { if(e.id) return '#'+e.id; if(e.name) return e.tagName.toLowerCase()+'[name="'+e.name+'"]'; return e.tagName.toLowerCase(); };
    const out = [];
    all('input,select,textarea,button,a,table').forEach((e, i) => {
      const tag=e.tagName.toLowerCase(), type=(e.getAttribute('type')||'').toLowerCase();
      const o={i,tag,id:e.id||'',name:e.getAttribute('name')||'',cls:String(e.className||'').slice(0,80),type,visible:vis(e),text:'',label:labelFor(e),modal:!!(e.closest&&e.closest('.modal,[role=dialog]')),selector:selector(e)};
      if(tag==='button'||tag==='a') o.text=safeText(tx(e)||e.value||e.getAttribute('aria-label')||'');
      if(tag==='input'||tag==='textarea') o.text=safe(e.getAttribute('placeholder')||'');
      if(tag==='select') o.text=safeText(e.options[e.selectedIndex] ? e.options[e.selectedIndex].text : '');
      if(tag==='table') { const hs=all('thead th',e).map(th=>clean(tx(th))); o.headers=hs.map(h=>safe(h));
        // some of the site's tables keep their titles in the first row
        const first=hs.length?null:e.querySelector('tr'), titles=first?Array.from(first.children).map(x=>clean(tx(x))):hs;
        o.rows=all('tbody tr',e).slice(0,5).map(r=>{ const c=Array.from(r.children).map(x=>safe(tx(x))); return c.map((v,k)=>(r!==first&&privateColumn(titles[k]))||(k>0&&private_(c[k-1]))?(v?'•••':''):v); }); }
      out.push(o);
    });
    const result={version:SMC.version,path:location.pathname,count:out.length,items:out}; notifyPage({kind:'diagnostic',path:result.path,count:result.count}); return J(result);
  }
})();
