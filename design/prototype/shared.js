/* Taskly 原型共享工具：示例数据时钟、日期、图标、详情层定位 */
window.Taskly = (function () {
  // Use local calendar dates rather than UTC, which can shift the day.
  const now = new Date();
  const TODAY = now.getFullYear() + '-' + String(now.getMonth() + 1).padStart(2, '0') + '-' + String(now.getDate()).padStart(2, '0');

  const svg = function (body) {
    return '<svg class="icon" viewBox="0 0 16 16" aria-hidden="true" focusable="false">' + body + '</svg>';
  };
  const stroke = 'fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"';

  const ICONS = {
    today: svg('<rect x="2.4" y="3.6" width="11.2" height="10" rx="2" ' + stroke + '/><path d="M2.4 6.4h11.2M5.6 2.4v2.2M10.4 2.4v2.2" ' + stroke + '/><text x="8" y="12" text-anchor="middle" fill="currentColor" font-size="5.5" font-weight="700">' + now.getDate() + '</text>'),
    check: svg('<path d="M3.6 8.6l3 3 5.8-7" ' + stroke + '/>'),
    info: svg('<circle cx="8" cy="8" r="6.1" ' + stroke + '/><path d="M8 7.3v3.9" ' + stroke + '/><circle cx="8" cy="5.1" r=".85" fill="currentColor"/>'),
    calendar: svg('<rect x="2.4" y="3.6" width="11.2" height="10" rx="2" ' + stroke + '/><path d="M2.4 7h11.2M5.6 2.4v2.2M10.4 2.4v2.2" ' + stroke + '/>'),
    clock: svg('<circle cx="8" cy="8" r="6.1" ' + stroke + '/><path d="M8 4.9V8l2.1 1.3" ' + stroke + '/>'),
    flag: svg('<path d="M4.4 13V3.4h6.2l-1 2.1 1 2.1H4.4" ' + stroke + '/>'),
    tag: svg('<path d="M3 3h4.7l5.3 5.3-4.7 4.7L3 7.7V3z" ' + stroke + '/><circle cx="5.6" cy="5.6" r=".9" fill="currentColor"/>'),
    plus: svg('<path d="M8 3.4v9.2M3.4 8h9.2" ' + stroke + '/>'),
    search: svg('<circle cx="7.2" cy="7.2" r="4.2" ' + stroke + '/><path d="M10.4 10.4l3.2 3.2" ' + stroke + '/>'),
    lines: svg('<path d="M3 4.6h10M3 8h10M3 11.4h6.6" ' + stroke + '/>'),
    checkCircle: svg('<circle cx="8" cy="8" r="6.1" ' + stroke + '/><path d="M5.4 8.2l1.9 1.9 3.5-4.1" ' + stroke + '/>'),
    chevRight: svg('<path d="M6.4 4.2l3.8 3.8-3.8 3.8" ' + stroke + '/>'),
    chevDown: svg('<path d="M4.2 6.4l3.8 3.8 3.8-3.8" ' + stroke + '/>'),
    x: svg('<path d="M4.4 4.4l7.2 7.2M11.6 4.4l-7.2 7.2" ' + stroke + '/>'),
    settings: svg('<circle cx="8" cy="8" r="2.3" ' + stroke + '/><path d="M6.5 1.8h3l.5 1.7 1.5.9 1.7-.4 1.5 2.6-1.2 1.3v1.7l1.2 1.3-1.5 2.6-1.7-.4-1.5.9-.5 1.7h-3l-.5-1.7-1.5-.9-1.7.4-1.5-2.6 1.2-1.3V7.9L1.3 6.6l1.5-2.6 1.7.4L6 3.5z" ' + stroke + '/>'),
    theme: svg('<circle cx="8" cy="8" r="6.1" ' + stroke + '/><path d="M8 1.9a6.1 6.1 0 010 12.2z" fill="currentColor"/>'),
    trash: svg('<path d="M3.4 4.8h9.2M6.4 4.8V3.2h3.2v1.6M5.2 4.8l.5 8h4.6l.5-8" ' + stroke + '/>'),
    pencil: svg('<path d="M10.8 2.9l2.3 2.3-7.5 7.5-3 .7.7-3 7.5-7.5z" ' + stroke + '/>'),
    folder: svg('<path d="M1.9 4.5a1.1 1.1 0 011.1-1.1h3.2l1.4 1.6h5.4a1.1 1.1 0 011.1 1.1v6.4a1.1 1.1 0 01-1.1 1.1H3a1.1 1.1 0 01-1.1-1.1z" ' + stroke + '/>'),
    file: svg('<path d="M4 1.9h4.9l3.2 3.2v8.3a.7.7 0 01-.7.7H4a.7.7 0 01-.7-.7V2.6a.7.7 0 01.7-.7z" ' + stroke + '/><path d="M8.9 1.9v3.2h3.2" ' + stroke + '/>')
  };

  const esc = function (s) {
    return String(s == null ? '' : s).replace(/[&<>"']/g, function (c) {
      return { '&': '&amp;', '<': '&lt;', '>': '&gt;', '"': '&quot;', "'": '&#39;' }[c];
    });
  };

  function addDays(iso, n) {
    const p = iso.split('-').map(Number);
    const dt = new Date(p[0], p[1] - 1, p[2] + n);
    return dt.getFullYear() + '-' + String(dt.getMonth() + 1).padStart(2, '0') + '-' + String(dt.getDate()).padStart(2, '0');
  }

  function fmtDate(iso) {
    if (!iso) return '';
    const p = iso.split('-').map(Number);
    return p[1] + '月' + p[2] + '日';
  }

  function bucket(t) {
    if (!t.date) return '';
    if (t.date < TODAY) return 'over';
    if (t.date === TODAY) return 'today';
    return 'future';
  }

  function dueText(t) {
    const b = bucket(t);
    if (!b) return '';
    if (b === 'over') return (t.date === addDays(TODAY, -1) ? '昨天' : fmtDate(t.date)) + ' · 已逾期';
    if (b === 'today') return '今天' + (t.time ? ' ' + t.time : '');
    return (t.date === addDays(TODAY, 1) ? '明天' : fmtDate(t.date)) + (t.time ? ' ' + t.time : '');
  }

  function place(card, row, container) {
    if (!card || !row || !container) return;
    card.hidden = false;
    card.style.maxHeight = '';
    card.style.overflowY = '';
    const r = row.getBoundingClientRect();
    const c = container.getBoundingClientRect();
    // A clamped popover stops above the status bar so the bar stays readable.
    const bar = container.querySelector('.statusbar');
    const reserved = bar ? bar.offsetHeight : 0;
    const available = Math.max(0, c.height - 20 - reserved);
    card.style.maxHeight = available + 'px';
    card.style.overflowY = 'auto';
    const maxTop = Math.max(8, c.height - card.offsetHeight - 12 - reserved);
    const top = Math.min(Math.max(r.top - c.top - 6, 8), maxTop);
    card.style.top = top + 'px';
    card.style.right = '16px';
  }

  function announce(msg) {
    const live = document.getElementById('live');
    if (!live) return;
    live.textContent = '';
    window.setTimeout(function () { live.textContent = msg; }, 30);
  }

  /* ==== 主题：全站唯一真源，设置页写入、各页读取 ==== */
  const THEME_KEY = 'taskly.theme';
  const themeListeners = [];
  let memTheme = null;

  function readTheme() {
    if (memTheme) return memTheme;
    try {
      const v = window.localStorage.getItem(THEME_KEY);
      if (v === 'light' || v === 'dark' || v === 'system') return v;
    } catch (e) { /* 存储不可用时退回系统外观 */ }
    return 'system';
  }

  function systemDark() {
    return !!(window.matchMedia && window.matchMedia('(prefers-color-scheme: dark)').matches);
  }

  function applyTheme(mode) {
    const m = mode || readTheme();
    const dark = m === 'dark' || (m !== 'light' && systemDark());
    const wins = document.querySelectorAll('.window');
    Array.prototype.forEach.call(wins, function (w) { w.classList.toggle('dark', dark); });
    document.documentElement.setAttribute('data-taskly-theme', dark ? 'dark' : 'light');
    return { mode: m, dark: dark };
  }

  function notifyTheme(st) {
    themeListeners.forEach(function (fn) { try { fn(st); } catch (e) { /* 通知失败不影响主题 */ } });
  }

  function setTheme(mode) {
    const next = mode === 'light' || mode === 'dark' ? mode : 'system';
    try {
      window.localStorage.setItem(THEME_KEY, next);
      memTheme = null;
    } catch (e) { memTheme = next; /* 仅当前页生效 */ }
    const st = applyTheme(next);
    notifyTheme(st);
    return st;
  }

  function initTheme() {
    const st = applyTheme(readTheme());
    window.addEventListener('storage', function (event) {
      if (event.key !== THEME_KEY && event.key !== null) return;
      // Ignore sessionStorage and unrelated storage areas.
      try { if (event.storageArea !== window.localStorage) return; }
      catch (e) { return; }
      memTheme = null;
      notifyTheme(applyTheme(readTheme()));
    });
    if (window.matchMedia) {
      const mq = window.matchMedia('(prefers-color-scheme: dark)');
      const onSystem = function () {
        if (readTheme() === 'system') notifyTheme(applyTheme('system'));
      };
      if (mq.addEventListener) mq.addEventListener('change', onSystem);
      else if (mq.addListener) mq.addListener(onSystem);
    }
    return st;
  }

  const memory = {};
  function readPreference(key, fallback) {
    if (Object.prototype.hasOwnProperty.call(memory, key)) return memory[key];
    try { return localStorage.getItem('taskly.' + key) || fallback; }
    catch (e) { return fallback; }
  }
  function writePreference(key, value) {
    try {
      localStorage.setItem('taskly.' + key, value);
      delete memory[key];
      return true;
    } catch (e) {
      memory[key] = value;
      return false;
    }
  }
  function prepareDetails(task) {
    const visible = {
      time: !!task.time || (task.remind && task.remind !== 'none'),
      priority: !!task.priority, tags: task.tags.length > 0,
      subtasks: task.subtasks.length > 0, url: !!task.url
    };
    document.querySelectorAll('[data-detail-field]').forEach(function (section) {
      section.open = !!visible[section.dataset.detailField];
    });
  }

  function readDemoData() {
    try { return JSON.parse(readPreference('demoData', 'null')); }
    catch (e) { return null; }
  }
  function saveDemoData(tasks) {
    writePreference('demoData', JSON.stringify({ format: 'taskly-prototype', version: 1, tasks: tasks }));
  }
  const api = {
    demoData: { read: readDemoData, save: saveDemoData },
    prepareDetails: prepareDetails,
    preferences: {
      get: readPreference, set: writePreference,
      defaultList: function () {
        const value = readPreference('defaultList', 'important');
        return ['work', 'home', 'important', 'reading'].indexOf(value) >= 0 ? value : 'important';
      }
    },
    TODAY: TODAY, ICONS: ICONS, esc: esc, addDays: addDays, fmtDate: fmtDate,
    bucket: bucket, dueText: dueText, place: place, announce: announce,
    theme: {
      get: readTheme,
      set: setTheme,
      apply: applyTheme,
      init: initTheme,
      onChange: function (fn) { if (typeof fn === 'function') themeListeners.push(fn); }
    }
  };

  if (document.readyState === 'loading') {
    document.addEventListener('DOMContentLoaded', function () { api.theme.init(); });
  } else {
    api.theme.init();
  }

  return api;
})();
