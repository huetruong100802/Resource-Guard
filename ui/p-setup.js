/* p-setup.js - Thiết lập lần đầu (hộp 3 bước, bỏ qua được) và hai công tắc "chạy cùng Windows" / "lối tắt" dùng chung với trang Cài đặt. PIN chỉ đặt được ở console. */
(function () {
  'use strict';
  var RG = window.RG, S = RG.S, esc = RG.esc;
  var Z = RG.setup = { info: null };

  function load() { return RG.api('/api/setup').then(function (j) { Z.info = j; return j; }); }
  function post(body) { return RG.api('/api/setup', { method: 'POST', body: body }); }

  /* Hai công tắc: dựng vào phần tử `el`. Mỗi lần bật/tắt gọi POST /api/setup (cùng logic với `rg autostart|shortcut`). */
  Z.toggles = function (el, onChange) {
    if (!el) return;
    function draw() {
      var i = Z.info || {};
      el.innerHTML = '<label class="sw-row"><input type="checkbox" id="swAuto"' + (i.autostart ? ' checked' : '') + '><span><b>Chạy cùng Windows</b><span class="small mut" style="display:block">Resource Guard tự mở ngầm khi bạn đăng nhập (không cần quyền admin). Tắt thì chỉ chạy khi bạn mở.</span></span></label>' +
        '<label class="sw-row"><input type="checkbox" id="swLnk"' + (i.shortcut ? ' checked' : '') + '><span><b>Lối tắt trong Start Menu</b><span class="small mut" style="display:block">Mở Resource Guard bằng một cú bấm; chạy ngầm nếu chưa chạy.</span></span></label>';
      [['swAuto', 'autostart'], ['swLnk', 'shortcut']].forEach(function (p) {
        var cb = document.getElementById(p[0]); if (!cb) return;
        cb.onchange = function () {
          var body = {}; body[p[1]] = cb.checked; cb.disabled = true;
          post(body).then(function () { return load(); }).then(function () { RG.toast((cb.checked ? 'Đã bật: ' : 'Đã tắt: ') + (p[1] === 'autostart' ? 'chạy cùng Windows' : 'lối tắt Start Menu'), 'ok'); if (onChange) onChange(); draw(); })
            .catch(function (e) { RG.toast('Không đổi được: ' + e.message, 'err', 8000); cb.checked = !cb.checked; cb.disabled = false; });
        };
      });
    }
    draw(); load().then(draw).catch(function () { });
  };

  /* Màn khám máy lần đầu (E1.3): tự quét -> kết quả theo dự án -> thiết lập khởi động/chế độ (bỏ qua được). */
  Z.firstRun = function () {
    var step = 0, mode = 'dry-run', done = false, m, timer = null;
    var scan = { state: 'idle', projects: [], total: 0, sig: null, msg: '' };
    function stopPoll() { if (timer) { clearInterval(timer); timer = null; } }
    function finish(save) {
      if (done) return; done = true; stopPoll();
      var p = save && S.policy && S.policy.mode === 'off' && mode !== 'off' ? RG.savePolicy(Object.assign(RG.clone(S.policy), { mode: 'dry-run' })).catch(function () { }) : Promise.resolve();
      p.then(function () { return post({ firstRunDone: true }); }).then(function () { return RG.loadPolicy().catch(function () { }); }).then(function () { if (m) m.close(true); if (save && mode === 'dry-run') RG.toast('Đang ở chế độ Chạy thử: một tuần nữa bạn sẽ thấy tôi dọn được gì.', 'ok', 8000); if (RG.pages[RG.cur] && RG.pages[RG.cur].refresh) RG.pages[RG.cur].refresh(); })
        .catch(function (e) { done = false; RG.toast('Không lưu được thiết lập: ' + e.message, 'err'); });
    }
    function loadResult() {
      Promise.all([RG.api('/api/projects'), RG.api('/api/agent-signals').catch(function () { return null; })]).then(function (r) {
        scan.projects = (r[0].projects || []).filter(function (p) { return p.reclaimableBytes > 0; });
        scan.total = scan.projects.reduce(function (a, p) { return a + p.reclaimableBytes; }, 0);
        scan.sig = r[1]; scan.state = 'done';
        if (step === 0 && !done) { step = 1; render(); }
      }).catch(function (e) { scan.state = 'error'; scan.msg = e.message; if (step === 0 && !done) render(); });
    }
    function startScan() {
      scan.state = 'running'; scan.msg = '';
      var t0 = Date.now();
      RG.api('/api/candidates/scan', { method: 'POST' }).catch(function () { }).then(function () {
        timer = setInterval(function () {
          if (Date.now() - t0 > 240000) { stopPoll(); scan.state = 'error'; scan.msg = 'Quét lâu hơn dự kiến'; if (step === 0 && !done) render(); return; }
          RG.api('/api/candidates').then(function (j) {
            var p = j.progress || {};
            if (p.status === 'running') { scan.msg = p.files ? 'Đã thấy ' + p.files + ' mục có thể dọn…' : ''; var el = RG.$('#khMsg', m.el); if (el) el.textContent = scan.msg; return; }
            if (p.status === 'error') { stopPoll(); scan.state = 'error'; scan.msg = p.message || 'Không quét được'; if (step === 0 && !done) render(); return; }
            if (p.status === 'done' && j.finishedUtc && Date.parse(j.finishedUtc) >= t0 - 5000) { stopPoll(); loadResult(); }
          }).catch(function () { });
        }, 1500);
      });
    }
    function facts() {
      var l = S.live, parts = [];
      if (l && l.totalRamGB) parts.push('RAM ' + RG.fmtGB(l.totalRamGB) + ' (đang trống ' + RG.fmtGB(l.availRamGB) + ')');
      (l && l.drives || []).slice(0, 3).forEach(function (d) { parts.push('ổ ' + esc(d.drive) + ' còn ' + RG.fmtGB(d.freeGB)); });
      return parts.length ? '<p class="small mut">Máy của bạn: ' + parts.join(' · ') + '.</p>' : '';
    }
    function dots() { return '<div class="su-dots" aria-label="Bước ' + (step + 1) + '/3">' + [0, 1, 2].map(function (i) { return '<i class="' + (i === step ? 'on' : '') + '"></i>'; }).join('') + '</div>'; }
    function body() {
      if (step === 0) {
        if (scan.state === 'error') return dots() + '<h4 class="dh">Chưa khám xong</h4><p>' + esc(scan.msg || 'Không quét được.') + ' Bạn vẫn dùng được Resource Guard; thử lại ở trang Ổ đĩa.</p>';
        return dots() + '<h4 class="dh">Đang khám máy của bạn…</h4><p>Tôi đang tìm các dự án trong thư mục làm việc và xem thứ gì trong đó tự tạo lại được (node_modules, bin, obj…). Chỉ đọc, chưa xoá gì.</p><p class="small mut" id="khMsg">' + esc(scan.msg) + '</p>' + facts();
      }
      if (step === 1) {
        var h = dots(), n = scan.projects.length;
        if (!n) h += '<h4 class="dh">Chưa thấy gì cần dọn</h4><p>Tôi không thấy thư mục build nào đủ cũ trong các thư mục làm việc. Nếu dự án của bạn nằm chỗ khác, thêm thư mục ở Cài đặt.</p>';
        else {
          h += '<h4 class="dh">Có thể lấy lại ' + RG.fmtBytes(scan.total) + ', ở ' + n + ' dự án</h4><div class="kh-list">';
          var max = scan.projects[0].reclaimableBytes || 1;
          scan.projects.slice(0, 6).forEach(function (p) {
            h += '<div class="kh-proj"><div class="kh-name">' + esc(p.name) + (p.agentActive ? ' <span class="pill" title="Có phiên AI agent đang mở trong dự án này">agent đang mở</span>' : '') + '</div>' +
              '<div class="kh-bar"><i style="width:' + Math.max(3, Math.round(100 * p.reclaimableBytes / max)) + '%"></i></div><div class="kh-size num">' + RG.fmtBytes(p.reclaimableBytes) + '</div>' +
              '<div class="small mut kh-sub">sửa lần cuối ' + RG.timeAgo(p.lastModifiedUtc) + '</div></div>';
          });
          if (n > 6) h += '<div class="small mut">và ' + (n - 6) + ' dự án khác.</div>';
          h += '</div>';
        }
        if (scan.sig && scan.sig.show) {
          h += '<div class="alert info" style="margin-top:10px"><div><b>Có vẻ máy bạn dùng AI agent</b><ul class="kh-sig">' + scan.sig.signals.map(function (s) { return '<li>' + esc(s.text) + '</li>'; }).join('') + '</ul>' +
            '<div class="small">Nối agent để Resource Guard kiểm RAM trước mỗi lần build nặng. <a href="#settings" id="khConn">Mở Cài đặt › Kết nối agent</a>.</div></div></div>';
        }
        return h + '<p class="small mut" style="margin-top:10px">Chưa xoá gì; bạn duyệt từng thứ ở trang Ổ đĩa. Từ hôm nay tôi bắt đầu ghi chép máy của bạn; sau 7 ngày tôi biết thế nào là bình thường với máy này.</p>';
      }
      return dots() + '<h4 class="dh">Khởi động và chế độ tự động</h4><div id="suTog"></div><p class="small mut" style="margin-top:8px">Chọn cách Resource Guard tự dọn khi máy thiếu chỗ. Đổi bất cứ lúc nào ở trang Ổ đĩa.</p>' +
        [['dry-run', 'Chạy thử (khuyên dùng)', 'Một tuần nữa tôi sẽ cho bạn xem tôi sẽ dọn được gì. Chưa xoá gì cả.'], ['off', 'Tắt', 'Không làm gì tự động. Bạn dọn tay ở trang Ổ đĩa.'], ['on', 'Bật', 'Tự dọn thật khi cần. Cần đặt PIN trước.']].map(function (o) {
          return '<label class="su-opt"><input type="radio" name="suMode" value="' + o[0] + '"' + (mode === o[0] ? ' checked' : '') + '><span><b>' + o[1] + '</b><span class="small mut" style="display:block">' + o[2] + '</span></span></label>';
        }).join('') + (mode === 'on' ? '<div class="alert info" style="margin-top:8px"><div class="small">PIN chỉ đặt được ở terminal, không qua trình duyệt: chạy <span class="mono">rg pin</span>, rồi vào trang Ổ đĩa và chọn Bật. Tạm thời tôi để ở chế độ Chạy thử.</div></div>' : '');
    }
    function render() {
      var b = RG.$('.body', m.el); b.innerHTML = body();
      var acts = RG.$('.acts', m.el); acts.innerHTML = '';
      function btn(label, cls, fn) { var x = document.createElement('button'); x.className = 'btn ' + cls; x.textContent = label; x.onclick = fn; acts.appendChild(x); return x; }
      btn('Bỏ qua', '', function () { finish(false); });
      var sp = document.createElement('span'); sp.style.flex = '1'; acts.appendChild(sp);
      if (step === 0) btn(scan.state === 'error' ? 'Tiếp' : 'Làm sau', scan.state === 'error' ? 'primary' : '', function () { stopPoll(); step = 2; render(); });
      if (step === 1) btn('Tiếp', 'primary', function () { step = 2; render(); });
      if (step === 2) { btn('Quay lại', '', function () { step = scan.state === 'done' ? 1 : 0; render(); }); btn('Hoàn tất', 'primary', function () { finish(true); }); }
      if (step === 2) Z.toggles(RG.$('#suTog', m.el));
      RG.$$('input[name=suMode]', m.el).forEach(function (r) { r.onchange = function () { mode = r.value; render(); }; });
      var kc = RG.$('#khConn', m.el); if (kc) kc.onclick = function () { finish(false); };
      var f = RG.$('.btn.primary', acts); if (f) f.focus();
    }
    m = RG.modal({ title: 'Chào mừng đến Resource Guard', html: '', actions: [], onClose: stopPoll });
    m.el.classList.add('wide');
    render();
    startScan();
  };

  /* Gọi sau khi vào app: mở hộp nếu chưa thiết lập. Chỉ hỏi một lần mỗi phiên trang. */
  Z.check = function () {
    load().then(function (j) { if (j && j.firstRun && !Z.shown) { Z.shown = true; Z.firstRun(); } }).catch(function () { });
  };
})();
