/* p-day.js - "Dòng thời gian" (#day): một câu mở đầu, thẻ "Resource Guard đã làm gì cho bạn" (chỉ số đo được) và các việc trong tuần,
   mỗi việc có "vì sao". Dữ liệu từ /api/timeline (nhật ký preflight, journal dọn dẹp/khôi phục, hồ sơ ca bệnh); UI không gửi gì. */
(function () {
  'use strict';
  var RG = window.RG, esc = RG.esc, $ = RG.$;
  var D = { t: null, days: 7 };
  var WD = ['Chủ nhật', 'Thứ Hai', 'Thứ Ba', 'Thứ Tư', 'Thứ Năm', 'Thứ Sáu', 'Thứ Bảy'];

  function load() { return RG.api('/api/timeline?days=' + D.days).then(function (j) { D.t = j; }).catch(function () { D.t = null; }); }
  function parse(ts) { var m = /^(\d{4})-(\d\d)-(\d\d)[ T](\d\d):(\d\d)/.exec(String(ts || '')); return m ? new Date(+m[1], +m[2] - 1, +m[3], +m[4], +m[5]) : null; }
  function dayLabel(ts) {
    var d = parse(ts); if (!d) return esc(RG.fmtLocal(ts));
    var now = new Date(), t0 = new Date(now.getFullYear(), now.getMonth(), now.getDate()), d0 = new Date(d.getFullYear(), d.getMonth(), d.getDate());
    var diff = Math.round((t0 - d0) / 86400000), hm = ('0' + d.getHours()).slice(-2) + ':' + ('0' + d.getMinutes()).slice(-2);
    var name = diff === 0 ? 'Hôm nay' : diff === 1 ? 'Hôm qua' : diff < 7 ? WD[d.getDay()] : ('0' + d.getDate()).slice(-2) + '/' + ('0' + (d.getMonth() + 1)).slice(-2);
    return name + ', ' + hm;
  }

  function valueCard(v) {
    if (!v) return '';
    var tiles = (v.tiles || []).map(function (t) {
      return '<div class="dy-tile' + (t.has ? '' : ' none') + '"><b class="num">' + esc(t.value) + '</b><span>' + esc(t.label) + '</span><span class="small mut">' + esc(t.note) + '</span></div>';
    }).join('');
    return '<div class="card dy-value"><h2>' + RG.icon('shield') + ' Resource Guard đã làm gì cho bạn' + RG.help('Chỉ những con số đo được trong ' + v.days + ' ngày qua, lấy từ biên lai dọn dẹp, nhật ký preflight và hồ sơ ca bệnh. Không có ước đoán “tiết kiệm được bao nhiêu”.') +
      '<span class="sp"></span><span class="small mut">' + v.days + ' ngày qua</span></h2><div class="dy-tiles">' + tiles + '</div></div>';
  }
  function itemHtml(it, i) {
    var btn = it.page ? ' <button class="btn sm" data-go="' + esc(it.page) + '">Xem</button>' : '';
    return '<li class="dy-it ' + esc(it.tone) + '"><time>' + esc(dayLabel(it.ts)) + '</time><p>' + esc(it.text) + btn + '</p>' +
      '<details class="dy-why"><summary>Vì sao?</summary><div class="small">' + esc(it.why) + '</div></details></li>';
  }
  function draw() {
    var el = $('#dyBody'); if (!el) return; var t = D.t;
    if (!t) { el.innerHTML = '<div class="card"><div class="small mut">Đang đọc dòng thời gian…</div></div>'; return; }
    var items = t.items || [];
    var h = '<div class="dy-head"><h1>' + esc(t.headline) + '</h1><span class="seg sm" role="group" aria-label="Khoảng thời gian">' + [7, 14, 30].map(function (d) { return '<button data-d="' + d + '" aria-pressed="' + (D.days === d) + '">' + d + ' ngày</button>'; }).join('') + '</span></div>' + valueCard(t.value);
    h += '<section class="card dy-log" aria-label="Dòng thời gian"><h2>' + RG.icon('clock') + ' ' + (D.days === 7 ? 'Tuần này' : D.days + ' ngày qua') + '</h2>';
    h += items.length ? '<ol>' + items.map(itemHtml).join('') + '</ol>' : '<div class="small mut">Chưa có gì đáng ghi trong khoảng này. Khi agent bị bảo chờ, khi có mục được dọn hoặc khôi phục, hay khi có ca bệnh mới, nó sẽ hiện ở đây kèm lý do.</div>';
    el.innerHTML = h + '</section>';
    RG.$$('[data-d]', el).forEach(function (b) { b.onclick = function () { D.days = +b.getAttribute('data-d'); D.t = null; draw(); load().then(draw); }; });
    RG.$$('[data-go]', el).forEach(function (b) { b.onclick = function () { RG.go(b.getAttribute('data-go')); }; });
  }
  RG.pages.day = {
    title: 'Dòng thời gian',
    render: function (el) { el.innerHTML = '<div id="dyBody"></div>'; draw(); load().then(function () { if (RG.cur === 'day') draw(); }); },
    live: function () { }
  };
})();
