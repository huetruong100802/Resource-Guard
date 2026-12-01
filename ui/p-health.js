/* p-health.js - "Sức khoẻ máy" (#health): một câu tổng kết, thẻ ca bệnh (triệu chứng -> chẩn đoán -> bằng chứng -> đơn -> theo dõi),
   ô hỏi, hồ sơ dài hạn 30/90/180 ngày và bản tin tuần. Ba tầng chiều sâu trên một trang: câu tổng kết -> thẻ ca -> biểu đồ/bằng chứng (mở "Vì sao nghĩ vậy?").
   UI chỉ gửi mã ca (fingerprint), mã lời khuyên và câu hỏi; không gửi đường dẫn. Mọi kết luận là ước tính, luôn ghi nguồn (số đo / AI) và độ chắc. */
(function () {
  'use strict';
  var RG = window.RG, S = RG.S, esc = RG.esc, $ = RG.$;
  var H = { f: null, c: null, prof: null, days: 90, asking: '', poll: null, wasRunning: false };
  var SEV = { info: ['Thông tin', 'keep'], watch: ['Đang theo dõi', 'keep'], warn: ['Nên xem', 'ask'], alert: ['Cần xử lý sớm', 'bad'] };
  var LIK = { high: 'khả năng cao', medium: 'khả năng vừa', low: 'khả năng thấp' };
  var CONF = { high: 'cao', medium: 'vừa', low: 'thấp' };
  var SUGGEST = ['Vì sao máy chậm chiều nay?', 'RAM đang bị ứng dụng nào chiếm?', 'Ổ đĩa còn đủ dùng bao lâu?'];

  function load() {
    return Promise.all([RG.api('/api/diagnosis').catch(function () { return null; }), RG.api('/api/diagnosis/cases').catch(function () { return null; })]).then(function (r) { H.f = r[0]; H.c = r[1]; });
  }
  function loadProf() { return RG.api('/api/health/profile?days=' + H.days).then(function (j) { H.prof = j; }).catch(function () { H.prof = null; }); }
  function running() { var p = H.c && H.c.progress; return !!(p && p.status === 'running'); }
  function advice(id) { var a = (H.c && H.c.advice) || []; for (var i = 0; i < a.length; i++) if (a[i].id === id) return a[i]; return null; }
  function lastDiag(c) { var d = c.diagnoses || []; return d.length ? d[d.length - 1] : null; }
  function tsNorm(t) { t = String(t || ''); if (t.length === 10) return t + ' 12:00'; if (t.length === 13) return t + ':00'; return t.slice(0, 16); }
  function dayFmt(ts) { var s = RG.fmtLocal(ts); return s.split(' ')[0]; }
  function srcLabel(d) { return d && d.source === 'ai' ? 'AI' + (d.provider ? ' (' + esc(d.provider) + ')' : '') + ', đã qua bộ lọc số liệu' : 'kết luận tự động từ số đo'; }

  /* ----- Đầu trang ----- */
  function drawHead() {
    var el = $('#hlHead'); if (!el) return;
    var f = H.f;
    if (!f) { el.innerHTML = '<div class="card"><div class="small mut">Đang đọc kết quả dò…</div></div>'; return; }
    var worst = 0; (f.findings || []).forEach(function (x) { worst = Math.max(worst, ['info', 'watch', 'warn', 'alert'].indexOf(x.severity)); });
    var cls = !(f.findings || []).length ? 'ok' : (worst >= 3 ? 'bad' : (worst >= 2 ? 'caut' : 'watch'));
    var h = '<div class="card hl-head ' + cls + '"><div class="hl-line1">' + RG.icon((f.findings || []).length ? 'alert' : 'check') + '<span class="hl-big" id="hlSentence">' + esc(f.healthLine || '') + '</span><span class="sp"></span>' +
      '<button class="btn sm" id="hlRefresh"' + (H.asking === 'refresh' ? ' disabled' : '') + '>' + RG.icon('refresh') + ' Dò lại</button></div>';
    var sub = [];
    if (f.dataDays != null) sub.push('Dựa trên ' + f.dataDays + ' ngày ghi chép' + (f.learning ? ' (còn ít, kết luận có thể chưa chắc)' : ''));
    if (f.ts) sub.push('dò lúc ' + esc(RG.fmtLocal(f.ts)));
    h += '<div class="small mut" style="margin-top:4px">' + (sub.length ? sub.join(' · ') + '. ' : '') + 'Mọi kết luận ở đây là ước tính; Resource Guard không tự xoá hay tắt gì vì chúng.</div>';
    if (f.learning) h += '<div class="hl-learn"><div class="hl-learn-bar"><i style="width:' + Math.min(100, Math.round(100 * (f.dataDays || 0) / ((f.dataDays || 0) + (f.remainingDays || 0) || 1))) + '%"></i></div><span class="small mut">Đang học máy của bạn: còn ' + (f.remainingDays || 0) + ' ngày nữa để biết thế nào là bình thường.</span></div>';
    el.innerHTML = h + '</div>';
    var b = $('#hlRefresh'); if (b) b.onclick = function () { H.asking = 'refresh'; drawHead(); RG.api('/api/diagnosis/refresh', { method: 'POST' }).then(function () { setTimeout(function () { load().then(function () { H.asking = ''; draw(); }); }, 4500); }).catch(function (e) { H.asking = ''; RG.toast(e.message, 'bad'); drawHead(); }); };
  }

  /* ----- Thẻ ca bệnh ----- */
  function chartRows(e) { return (e.points || []).map(function (p) { return { ts: tsNorm(p.t), v: p.v }; }); }
  function caseMarkers(c, rows) {
    var out = [], since = c.since || (c.latest && c.latest.since);
    if (since) out.push({ ts: tsNorm(since), type: 'policy-change', label: 'Bắt đầu' });
    ((c.latest && c.latest.evidence) || []).forEach(function (e) { if (e.kind === 'event') out.push({ ts: tsNorm(e.ts), type: 'system', label: e.label + (e.name ? ': ' + e.name : '') }); });
    if (H.prof && rows.length) { var a = RG.tsMs(rows[0].ts), z = RG.tsMs(rows[rows.length - 1].ts); (H.prof.markers || []).forEach(function (m) { var t = RG.tsMs(m.ts); if (t >= a && t <= z && m.kind !== 'boot') out.push(m); }); }
    return out;
  }
  function evidenceHtml(c, i) {
    var ev = (c.latest && c.latest.evidence) || [], h = '';
    ev.forEach(function (e, k) {
      if (e.kind === 'series') h += '<div class="hl-ev"><div class="small"><b>' + esc(e.label) + '</b> <span class="mut">(' + esc(e.unit || '') + ')</span></div><svg class="hl-chart" id="hc-' + i + '-' + k + '" data-i="' + i + '" data-k="' + k + '"></svg></div>';
    });
    var stats = ev.filter(function (e) { return e.kind === 'stat'; }).map(function (e) { return '<span class="pill">' + esc(e.label) + ': <b>' + esc(e.value) + (e.unit ? ' ' + esc(e.unit) : '') + '</b></span>'; }).join(' ');
    if (stats) h += '<div class="hl-stats">' + stats + '</div>';
    var evs = ev.filter(function (e) { return e.kind === 'event'; }).map(function (e) { return '<li>' + esc(RG.fmtLocal(e.ts)) + ': ' + esc(e.label) + (e.name ? ' <b>' + esc(e.name) + '</b>' : '') + '</li>'; }).join('');
    if (evs) h += '<ul class="hl-evs small">' + evs + '</ul>';
    return h || '<div class="small mut">Chưa có bằng chứng dạng biểu đồ.</div>';
  }
  function drawCharts(card) {
    var i = +card.getAttribute('data-ci'), c = H.cases[i]; if (!c) return;
    RG.$$('svg.hl-chart', card).forEach(function (svg) {
      var e = ((c.latest && c.latest.evidence) || [])[+svg.getAttribute('data-k')]; if (!e) return;
      var rows = chartRows(e);
      RG.lineChart(svg, rows, { key: 'v', color: RG.css('--ram'), fit: true, area: true, unit: ' ' + (e.unit || ''), markers: caseMarkers(c, rows), xfmt: dayFmt, minPoints: 3, onMarker: function (m) { RG.toast(m.label); } });
    });
  }
  function caseHtml(c, i) {
    var f = c.latest || {}, d = lastDiag(c), sev = SEV[c.severity] || SEV.info, tp = (c.treatments || []).slice(-1)[0], top = d && d.hypotheses && d.hypotheses[0];
    var h = '<div class="card hl-case" data-ci="' + i + '"><div class="hl-top"><span class="pill ' + sev[1] + '">' + esc(sev[0]) + '</span> <span class="pill">' + esc(c.status) + '</span>' +
      (c.occurrences > 1 ? ' <span class="pill bad" title="Ca này đã khỏi rồi xuất hiện lại">tái phát lần ' + (c.occurrences - 1) + '</span>' : '') + '<span class="sp"></span><span class="small mut">từ ' + esc(RG.fmtLocal(c.since ? tsNorm(c.since) : c.firstSeen)) + '</span></div>';
    h += '<h3>' + esc(d ? d.title : f.summary) + '</h3><p>' + esc(d ? d.summary : f.summary) + '</p>';
    h += '<div class="small mut">Độ chắc: <b>' + esc(CONF[f.confidence] || '–') + '</b>' + (f.dataSufficiency ? ' · cần ' + esc(f.dataSufficiency.need) + ', đã có ' + esc(f.dataSufficiency.have) : '') + ' · nguồn: ' + srcLabel(d) + '</div>';
    if (d && d.hypotheses && d.hypotheses.length) h += '<ol class="hl-hyp">' + d.hypotheses.map(function (x) { return '<li>' + esc(x.cause) + ' <span class="pill keep">' + esc(LIK[x.likelihood] || '') + '</span> <span class="small mut">(' + (x.evidence || []).length + ' bằng chứng)</span></li>'; }).join('') + '</ol>';
    if (d && d.uncertainty) h += '<div class="small mut">Chưa chắc: ' + esc(d.uncertainty) + '</div>';
    h += '<details class="hl-why"><summary>Vì sao nghĩ vậy?</summary>' + evidenceHtml(c, i) + '</details>';
    var rx = d && d.prescription, a = rx && rx.adviceId ? advice(rx.adviceId) : null;
    if (a) {
      h += '<div class="hl-rx"><div><b>' + esc(a.title) + '</b></div><div class="small">' + esc(a.text) + '</div><div class="hl-btns">';
      if (a.kind === 'page' && a.page) h += '<button class="btn sm" data-act="go" data-p="' + esc(a.page.replace('#', '')) + '">Mở trang Ổ đĩa</button>';
      h += '<button class="btn sm primary" data-act="treat" data-id="' + esc(a.id) + '"' + (c.status === 'đã kê đơn' ? ' disabled' : '') + '>' + RG.icon('check') + ' Tôi đã làm việc này</button></div></div>';
    }
    if (tp) h += '<div class="hl-follow small">' + RG.icon('clock') + ' Theo dõi: ' + (tp.outcome ? 'đã kiểm lúc ' + esc(RG.fmtLocal(tp.followUp.checkedAt || tp.when)) + ' - <b>' + esc(tp.outcome) + '</b>' + (tp.outcome === 'không hiệu quả' ? '. Lần hỏi AI sau sẽ đổi giả thuyết.' : '') : (tp.followUp && tp.followUp.dueLocal ? 'sẽ kiểm lại lúc ' + esc(RG.fmtLocal(tp.followUp.dueLocal)) + ' (mong đợi: ' + esc(tp.followUp.expect) + ')' : 'đã ghi nhận')) + '</div>';
    var left = H.c && H.c.usage ? Math.max(0, H.c.usage.maxCalls - H.c.usage.calls) : 0, prov = H.c && H.c.provider;
    var askOff = running() || !prov || !left;
    h += '<div class="hl-btns"><button class="btn sm" data-act="ask"' + (askOff ? ' disabled' : '') + ' title="' + esc(!prov ? 'Chưa có nhà cung cấp AI nào dùng được (Cài đặt > Kết nối agent)' : ('Gửi số đo của ca này (không tên file, không đường dẫn) tới ' + prov.label + (prov.local ? ' (chạy trên máy bạn)' : ' (dịch vụ đám mây; tên dự án được thay bằng bí danh)') + '. Còn ' + left + ' lượt hôm nay.')) + '">' + RG.icon('spark') + ' Hỏi AI' + (prov ? ' <span class="small mut">' + esc(prov.local ? 'cục bộ' : 'đám mây') + '</span>' : '') + '</button>' +
      '<button class="btn sm" data-act="normal" title="Ẩn cảnh báo này; chỉ ảnh hưởng thông báo, không đổi chính sách dọn dẹp. Hiện lại nếu tệ hơn.">Bình thường với máy tôi</button></div>';
    if (c.lastAsk && !c.lastAsk.ok && c.lastAsk.reason) h += '<div class="small mut">AI chưa trả lời được: ' + esc(c.lastAsk.reason) + '</div>';
    return h + '</div>';
  }
  function drawCases() {
    var el = $('#hlCases'); if (!el) return;
    var all = (H.c && H.c.cases) || [], act = all.filter(function (c) { return c.status !== 'khỏi' && c.status !== 'người dùng bảo bình thường'; }), done = all.filter(function (c) { return c.status === 'khỏi'; });
    var rank = { alert: 3, warn: 2, watch: 1, info: 0 };
    act.sort(function (a, b) { return (rank[b.severity] || 0) - (rank[a.severity] || 0); });
    H.cases = act.concat(done);
    var h = '';
    if (!act.length) h += '<div class="card hl-empty">' + RG.icon('check') + ' <span>' + ((H.f && H.f.learning) ? 'Chưa thấy gì bất thường. Tôi vẫn đang học máy của bạn.' : 'Không có ca nào đang theo dõi. Máy khoẻ.') + '</span></div>';
    act.forEach(function (c, i) { h += caseHtml(c, i); });
    if (done.length) h += '<details class="card hl-done"><summary>Đã khỏi (' + done.length + ')</summary>' + done.map(function (c, j) { var d = lastDiag(c); return '<div class="hl-done-row"><span>' + RG.icon('check') + ' ' + esc(d ? d.title : c.fingerprint) + '</span><span class="small mut">khỏi lúc ' + esc(RG.fmtLocal(c.resolvedAt)) + '</span></div>'; }).join('') + '</details>';
    el.innerHTML = h;
    RG.$$('.hl-case', el).forEach(function (card) {
      var det = RG.$('.hl-why', card);
      if (det) det.addEventListener('toggle', function () { if (det.open) drawCharts(card); });
      RG.$$('[data-act]', card).forEach(function (b) { b.onclick = function () { onAct(card, b); }; });
    });
    var first = RG.$('.hl-case .hl-why', el); if (first && act.length === 1) { first.open = true; drawCharts(first.parentNode); }
  }
  function onAct(card, b) {
    var c = H.cases[+card.getAttribute('data-ci')], act = b.getAttribute('data-act'), fp = c.fingerprint;
    if (act === 'go') return RG.go(b.getAttribute('data-p'));
    if (act === 'treat') return RG.api('/api/diagnosis/treat', { method: 'POST', body: { id: fp, adviceId: b.getAttribute('data-id') } }).then(function () { RG.toast('Đã ghi nhận. Tôi sẽ kiểm lại bằng số đo đúng hạn.'); return load(); }).then(draw).catch(function (e) { RG.toast(e.message, 'bad'); });
    if (act === 'normal') return RG.api('/api/diagnosis/normal', { method: 'POST', body: { id: fp } }).then(function () { RG.toast('Đã ghi nhận “bình thường với máy tôi”. Cảnh báo sẽ hiện lại nếu tệ hơn.'); setTimeout(function () { load().then(draw); }, 3500); }).catch(function (e) { RG.toast(e.message, 'bad'); });
    if (act === 'ask') return RG.api('/api/diagnosis/ask', { method: 'POST', body: { id: fp, force: true } }).then(function () { RG.toast('Đang hỏi AI…'); startPoll(); }).catch(function (e) { RG.toast(e.message, 'bad'); });
  }

  /* ----- Ô hỏi ----- */
  function askHtml() {
    var c = H.c || {}, prov = c.provider, u = c.usage, left = u ? Math.max(0, u.maxCalls - u.calls) : 0, p = c.progress, a = c.ask;
    var busy = p && p.status === 'running' && p.kind !== 'digest' && (H.asking === 'question' || p.message === 'đang trả lời câu hỏi');
    var h = '<div class="card hl-askbox"><h2>' + RG.icon('spark') + ' Hỏi về máy của bạn' + RG.help('Câu hỏi đi qua cùng vòng chẩn đoán có công cụ: AI chỉ đọc số đo (RAM, ổ, tiến trình, thay đổi hệ thống), tra thêm bằng công cụ chỉ-đọc và phải dẫn bằng chứng. Không có AI thì bạn nhận bản tóm tắt tất định.') + '</h2>' +
      '<div class="hl-askrow"><input type="text" id="hlQ" maxlength="300" placeholder="Ví dụ: Vì sao máy chậm chiều nay?" value="' + esc((a && a.question) || '') + '"><button class="btn primary" id="hlAskGo"' + (busy ? ' disabled' : '') + '>' + (busy ? '<span class="spin"></span> Đang trả lời…' : 'Hỏi') + '</button></div>';
    h += '<div class="hl-sugg">' + SUGGEST.map(function (s) { return '<button class="btn sm" data-q="' + esc(s) + '">' + esc(s) + '</button>'; }).join(' ') + '</div>';
    h += '<div class="small mut">' + (prov ? 'Câu hỏi và số đo (không tên file; đường dẫn người dùng thay bằng ~' + (prov.local ? '' : '; tên dự án thay bằng bí danh') + ') sẽ gửi tới <b>' + esc(prov.label) + '</b>' + (prov.local ? ' chạy trên máy bạn' : ' (dịch vụ đám mây)') + '. Còn ' + left + '/' + (u ? u.maxCalls : 0) + ' lượt AI hôm nay.' : 'Chưa có nhà cung cấp AI: câu trả lời sẽ là bản tóm tắt tự động từ số đo.') + '</div>';
    if (a && a.answer) {
      var d = a.answer;
      h += '<div class="hl-ans"><div class="small mut">Bạn hỏi: “' + esc(a.question) + '” · ' + esc(RG.fmtLocal(a.ts)) + '</div><h3>' + esc(d.title) + '</h3><p>' + esc(d.summary) + '</p>';
      if (d.hypotheses && d.hypotheses.length) h += '<ol class="hl-hyp">' + d.hypotheses.map(function (x) { return '<li>' + esc(x.cause) + ' <span class="pill keep">' + esc(LIK[x.likelihood] || '') + '</span> <span class="small mut">(' + (x.evidence || []).length + ' bằng chứng)</span></li>'; }).join('') + '</ol>';
      if (d.uncertainty) h += '<div class="small mut">Chưa chắc: ' + esc(d.uncertainty) + '</div>';
      h += '<div class="small mut">Nguồn: ' + srcLabel(d) + (a.source !== 'ai' && a.reason ? '. ' + esc(a.reason) : '') + '</div></div>';
    }
    return h + '</div>';
  }
  function drawAsk() {
    var el = $('#hlAsk'); if (!el) return; var keep = ($('#hlQ') || {}).value;
    el.innerHTML = askHtml();
    var q = $('#hlQ'); if (keep && !H.c.ask) q.value = keep;
    function go(text) {
      text = String(text || '').trim(); if (text.length < 3) { RG.toast('Hãy gõ câu hỏi (ít nhất 3 ký tự).', 'bad'); return; }
      H.asking = 'question'; RG.api('/api/diagnosis/question', { method: 'POST', body: { q: text } }).then(function () { startPoll(); }).catch(function (e) { H.asking = ''; RG.toast(e.message, 'bad'); });
    }
    $('#hlAskGo').onclick = function () { go(q.value); };
    q.onkeydown = function (e) { if (e.key === 'Enter') go(q.value); };
    RG.$$('[data-q]', el).forEach(function (b) { b.onclick = function () { q.value = b.getAttribute('data-q'); go(q.value); }; });
  }

  /* ----- Hồ sơ dài hạn ----- */
  function drawProfile() {
    var el = $('#hlProf'); if (!el) return;
    var p = H.prof, h = '<div class="card"><h2>' + RG.icon('clock') + ' Hồ sơ dài hạn' + RG.help('Nền RAM lúc máy rảnh và chỗ trống ổ đĩa theo ngày, kèm mốc: cài/gỡ phần mềm, mục tự khởi động mới, khởi động máy, dọn dẹp. Chỉ ghi tên + phiên bản + ngày, không có đường dẫn hay nội dung.') + '<span class="sp"></span>' +
      '<span class="seg sm" role="group" aria-label="Khoảng thời gian">' + [30, 90, 180].map(function (d) { return '<button data-d="' + d + '" aria-pressed="' + (H.days === d) + '">' + d + ' ngày</button>'; }).join('') + '</span></h2>';
    if (!p) h += '<div class="small mut">Đang đọc…</div>';
    else if (p.dataDays < 3) h += '<div class="small mut">Mới có ' + p.dataDays + ' ngày ghi chép. Biểu đồ sẽ hiện khi có từ 3 ngày.</div>';
    else {
      h += '<div class="small"><b>Nền RAM lúc máy rảnh</b> (GB, thấp hơn là tốt)</div><svg class="hl-chart tall" id="hpRam"></svg>';
      Object.keys(p.free || {}).slice(0, 2).forEach(function (L) { h += '<div class="small" style="margin-top:8px"><b>Chỗ trống ổ ' + esc(L) + '</b> (GB)</div><svg class="hl-chart tall" id="hpFree' + esc(L) + '" data-l="' + esc(L) + '"></svg>'; });
      var mk = (p.markers || []).filter(function (m) { return m.kind !== 'boot'; }).slice(-14).reverse();
      if (mk.length) h += '<ul class="hl-mk small">' + mk.map(function (m) { return '<li><span class="mut">' + esc(RG.fmtLocal(m.ts)) + '</span> ' + esc(m.label) + '</li>'; }).join('') + '</ul>';
    }
    el.innerHTML = h + '</div>';
    RG.$$('[data-d]', el).forEach(function (b) { b.onclick = function () { H.days = +b.getAttribute('data-d'); H.prof = null; drawProfile(); loadProf().then(drawProfile); }; });
    if (p && p.dataDays >= 3) {
      var svg = $('#hpRam'), rows = (p.ram || []).map(function (r) { return { ts: r.ts, idle: r.idle }; });
      RG.lineChart(svg, rows, { key: 'idle', color: RG.css('--ram'), fit: true, area: true, unit: ' GB', markers: p.markers, xfmt: dayFmt, minPoints: 3, onMarker: function (m) { RG.toast(m.label); } });
      RG.$$('svg[data-l]', el).forEach(function (s) { RG.lineChart(s, (p.free[s.getAttribute('data-l')] || []), { key: 'v', color: RG.css('--disk'), fit: true, area: true, unit: ' GB', markers: p.markers, xfmt: dayFmt, minPoints: 3, onMarker: function (m) { RG.toast(m.label); } }); });
    }
  }

  /* ----- Bản tin tuần ----- */
  function drawDigest() {
    var el = $('#hlDigest'); if (!el) return; var d = H.c && H.c.digest, st = (H.c && H.c.settings) || {}, prov = H.c && H.c.provider;
    var h = '<div class="card"><h2>' + RG.icon('inbox') + ' Bản tin tuần' + RG.help('3-5 câu dựng từ số đo của 7 ngày gần nhất. Bạn có thể nhờ AI kể lại; câu kể lại chỉ được giữ nếu mọi con số có trong dữ kiện. Thông báo Windows tối đa 1 lần mỗi tuần, tắt được.') + '</h2>';
    if (!d || !d.ready) h += '<div class="small mut">Bản tin đầu tiên sẽ có sau 7 ngày ghi chép' + (d ? ' (hiện có ' + d.dataDays + ' ngày)' : '') + '.</div>';
    else {
      h += '<div><b>' + esc(d.headline) + '</b> <span class="small mut">(tuần kết thúc ' + esc(d.weekEnding) + ')</span></div><ul class="hl-lines">' + d.lines.map(function (l) { return '<li>' + esc(l) + '</li>'; }).join('') + '</ul>';
      if (d.retold && d.retold.text) h += '<div class="hl-retold"><div class="small mut">AI kể lại (số liệu đã được kiểm với dữ kiện):</div>' + esc(d.retold.text) + '</div>';
      h += '<div class="hl-btns"><button class="btn sm" id="hdRetell"' + (!prov || running() ? ' disabled' : '') + '>' + RG.icon('spark') + ' Nhờ AI kể lại</button></div>';
    }
    h += '<label class="hl-check small"><input type="checkbox" id="hdNotify"' + (st.digestNotify !== false ? ' checked' : '') + '> Báo bằng thông báo Windows mỗi tuần (tối đa 1 lần)</label></div>';
    el.innerHTML = h;
    var n = $('#hdNotify'); if (n) n.onchange = function () { RG.api('/api/diagnosis/digest', { method: 'POST', body: { notify: n.checked } }).then(function () { RG.toast(n.checked ? 'Sẽ báo bản tin tuần.' : 'Đã tắt thông báo bản tin tuần.'); }).catch(function (e) { RG.toast(e.message, 'bad'); }); };
    var r = $('#hdRetell'); if (r) r.onclick = function () { RG.api('/api/diagnosis/digest', { method: 'POST', body: { retell: true } }).then(function () { RG.toast('Đang nhờ AI kể lại…'); startPoll(); }).catch(function (e) { RG.toast(e.message, 'bad'); }); };
  }

  /* ----- Vòng đời trang ----- */
  function draw() { drawHead(); drawCases(); drawAsk(); drawProfile(); drawDigest(); }
  function startPoll() {
    if (H.poll) return; H.wasRunning = true; H.since = Date.now() - 1500; H.t0 = Date.now();
    H.poll = setInterval(function () {
      if (RG.cur !== 'health') { clearInterval(H.poll); H.poll = null; return; }
      load().then(function () {
        /* bản ghi tiến độ của lượt trước (done/error) có thể còn đó vài giây trước khi job mới kịp ghi: chỉ tin bản ghi mới hơn lúc bấm */
        var pr = H.c && H.c.progress, fresh = !!(pr && Date.parse(pr.updatedUtc) >= H.since);
        if (running() || (!fresh && Date.now() - H.t0 < 25000)) return;
        clearInterval(H.poll); H.poll = null; H.asking = '';
        var p = H.c && H.c.progress; if (p && p.message) RG.toast(p.message, p.status === 'error' ? 'bad' : '');
        draw();
      });
    }, 2000);
  }
  RG.pages.health = {
    title: 'Sức khoẻ máy',
    render: function (el) {
      el.innerHTML = '<div id="hlHead"></div><div id="hlCases"></div><div id="hlAsk"></div><div id="hlProf"></div><div id="hlDigest"></div>';
      H.asking = ''; draw();
      Promise.all([load(), loadProf()]).then(function () { if (RG.cur !== 'health') return; draw(); if (running()) startPoll(); });
    },
    live: function () { if (RG.cur === 'health') { drawProfile(); var cs = RG.$$('.hl-case'); } }
  };
})();
