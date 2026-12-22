/**
 * Taskly — interactions, theming and i18n.
 */

document.addEventListener('DOMContentLoaded', () => {
    initSmoothScrolling();
    initScrollAnimations();
    initThemeToggle();
    initLanguageSwitcher();
});

// Smooth scrolling for in-page anchors.
function initSmoothScrolling() {
    document.querySelectorAll('a[href^="#"]').forEach(anchor => {
        anchor.addEventListener('click', function (e) {
            const targetId = this.getAttribute('href');
            if (targetId === '#' || !targetId || targetId === '#lang-toggle') return;

            const targetElement = document.querySelector(targetId);
            if (targetElement) {
                e.preventDefault();
                const headerOffset = 64;
                const elementPosition = targetElement.getBoundingClientRect().top;
                const offsetPosition = elementPosition + window.pageYOffset - headerOffset;

                window.scrollTo({
                    top: offsetPosition,
                    behavior: 'smooth'
                });
            }
        });
    });
}

// Reveal elements as they scroll into view.
function initScrollAnimations() {
    const observer = new IntersectionObserver((entries) => {
        entries.forEach(entry => {
            if (entry.isIntersecting) {
                entry.target.classList.add('is-visible');
                observer.unobserve(entry.target);
            }
        });
    }, { threshold: 0.12, rootMargin: '0px 0px -40px 0px' });

    document.querySelectorAll('.animate-on-scroll').forEach(el => observer.observe(el));
}

// ---- theme ----

// The inline head script sets data-theme before the stylesheet loads (no
// flash): from localStorage when the user picked manually, otherwise from
// the OS preference. The toggle flips it and remembers the choice.
const THEME_KEY = 'taskly-theme';

function initThemeToggle() {
    const btn = document.getElementById('theme-btn');
    if (!btn) return;
    btn.addEventListener('click', () => {
        const next = document.documentElement.dataset.theme === 'dark' ? 'light' : 'dark';
        document.documentElement.dataset.theme = next;
        try { localStorage.setItem(THEME_KEY, next); } catch (_) { /* private mode */ }
    });
}

// ---- i18n ----

// Language policy:
// 1. A user's explicit choice always wins and is persisted.
// 2. With no explicit choice, follow the browser/system locale on every visit.
// 3. Chinese locales use Simplified Chinese; other known locales use English.
// 4. If a locale cannot be detected at all, fall back to Chinese because Taskly's
//    current primary audience is Chinese-speaking.
//
// The v2 key intentionally does not reuse the legacy `taskly_lang` key. Older
// versions wrote the auto-detected language into that key on first visit, so it
// cannot tell an explicit user choice from an automatic choice. Starting fresh
// here restores true system-locale behavior without trapping existing visitors.
const LANGUAGE_OVERRIDE_KEY = 'taskly_lang_override_v2';
const LEGACY_LANGUAGE_KEY = 'taskly_lang';

const translations = {
    en: 'English',
    zh: '简体中文'
};

// Dictionary mode (index.html): elements carry data-i18n keys and the
// Chinese copy lives in the markup as the default; this table holds both
// languages. manual.html still uses the older per-element data-en/data-zh
// attributes — applied by the attribute pass below, so both pages keep
// working from this one script.
const i18n = {
    en: {
        'nav.features': 'Features',
        'nav.manual': 'Manual',
        'nav.cli': 'CLI',
        'nav.release': 'Release',
        'nav.theme': 'Toggle theme',
        'hero.eyebrow': 'Open source · Local-first · Native on every desktop',
        'hero.h1a': 'Organize your life,',
        'hero.h1b': 'one task at a time.',
        'hero.lead': 'Taskly is a clean, focused task manager with keyboard-friendly scheduling shortcuts, a CLI runnable from source for automation, and native apps for every desktop. Your data stays yours.',
        'hero.download': 'Download Taskly',
        'hero.download-mac': 'Download for macOS',
        'hero.download-win': 'Download for Windows',
        'hero.download-linux': 'Download for Linux',
        'hero.github': 'View on GitHub',
        'hero.shotAltLight': 'Taskly main window on macOS in light mode — smart lists, my lists and task rows',
        'hero.shotAltDark': 'Taskly main window on macOS in dark mode — smart lists, my lists and task rows',
        'features.title': 'Designed to fade into the background.',
        'features.subtitle': 'Calm colors, thoughtful typography, and nothing you don\u2019t need. So you can focus on doing, not managing.',
        'f1.title': 'Scheduling shortcuts',
        'f1.body': 'Add a modifier to any task: \u201cStandup @9am\u201d, \u201cBuy milk +1d\u201d, \u201cShip @5pm fri\u201d. Taskly extracts the time and leaves the rest as the task. No dials, no calendars.',
        'f1.tag': 'See the syntax \u2192',
        'f2.title': 'Private by design',
        'f2.body': 'Your tasks live in a local SQLite database. No account, no cloud, no tracking.',
        'f3.title': 'Truly cross-platform',
        'f3.body': 'Native apps for macOS, Windows, and Linux \u2014 same clean interface everywhere.',
        'f4.title': 'Back up and move safely',
        'f4.body': 'Quit all Taskly processes, then back up the whole data directory. Do not concurrently edit a cloud-synced SQLite file across devices; WAL is not cross-device synchronization.',
        'f4.tag': 'Keep your own copy.',
        'cli.title': 'A CLI that speaks JSON',
        'cli.body': 'Every Taskly operation has a stable JSON CLI \u2014 script it, pipe it, hand it to an AI agent. Stable exit codes, structured output, no surprises.',
        'cli.tag': 'Built for automation.',
        'lists.title': 'Organized lists',
        'lists.body': 'Separate Work, Life, and Ideas into color-coded lists that stay out of each other\u2019s way.',
        'release.eyebrow': 'Release',
        'release.title': 'Three desktops. One core.',
        'release.subtitle': 'Taskly ships on macOS, Windows and Linux \u2014 one Racket core behind a single Glaze web host, a JSON command line, and one local SQLite file. Download and install the desktop app; the command line currently runs from source.',
        'r1.title': 'One host · One core',
        'r1.body': 'The same web UI runs in the system webview on every desktop, with all planning logic in one Racket CS core behind typed routes.',
        'r2.title': 'In-app updates · all platforms',
        'r2.body': 'Silent checks at launch plus a manual check in Settings. The backend verifies an Ed25519-signed update manifest and downloads the artifact; the host installs it \u2014 your data is never touched.',
        'r3.title': 'Command line',
        'r3.body': 'Every planning method is available from the command line with stable JSON output and exit codes, using the same core and database as the app.',
        'r4.title': 'Source available · BUSL-1.1',
        'r4.body': 'The source is available under BUSL-1.1, which converts to MIT four years after each release. The data format and the command line are documented contracts.',
        'cta.download': 'Download from Releases',
        'cta.download-mac': 'Download for macOS',
        'cta.download-win': 'Download for Windows',
        'cta.download-linux': 'Download for Linux',
        'cta.all-releases': 'All releases',
        'cta.manual': 'Read the manual',
        'release.note': 'Every release carries SHA256SUMS plus a signed update manifest; macOS builds are ad-hoc signed. A Gatekeeper rejection is expected for these previews \u2014 do not disable system-wide protections; verify the checksum and use a trusted build (`/Applications/taskly.app`).',
        'footer.changelog': 'Changelog',
        'footer.feedback': 'Feedback',
        'footer.license': 'AGPL-3.0 license.'
    },
    zh: {
        'nav.features': '功能',
        'nav.manual': '手册',
        'nav.cli': '命令行',
        'nav.release': '发布',
        'nav.theme': '切换主题',
        'hero.eyebrow': '开源 · 本地优先 · 每个桌面都原生',
        'hero.h1a': '规划你的生活，',
        'hero.h1b': '一次一件。',
        'hero.lead': 'Taskly 是一款清爽、专注的任务管理器：支持便捷的排程速记、可从源码运行的命令行工具用于自动化，并为每个桌面平台提供原生应用。数据始终归你所有。',
        'hero.download': '下载 Taskly',
        'hero.download-mac': '下载 macOS 版',
        'hero.download-win': '下载 Windows 版',
        'hero.download-linux': '下载 Linux 版',
        'hero.github': '在 GitHub 查看',
        'hero.shotAltLight': 'Taskly 主窗口（macOS 浅色）：智能清单、我的列表与任务行',
        'hero.shotAltDark': 'Taskly 主窗口（macOS 深色）：智能清单、我的列表与任务行',
        'features.title': '设计，是为了退到幕后。',
        'features.subtitle': '宁静的色彩、考究的排版，没有多余的东西。让你专注于执行，而非管理。',
        'f1.title': '排程速记',
        'f1.body': '给任务加个修饰符：「Standup @9am」「买牛奶 +1d」「发布 @5pm fri」。Taskly 提取时间，剩下就是任务。无需拨盘，无需翻日历。',
        'f1.tag': '查看完整语法 →',
        'f2.title': '隐私优先',
        'f2.body': '任务存储在本地 SQLite 数据库。无需账号，无云端，无追踪。',
        'f3.title': '真正的跨平台',
        'f3.body': 'macOS、Windows、Linux 原生应用，到处都是同样清爽的界面。',
        'f4.title': '备份与安全迁移',
        'f4.body': '退出所有 Taskly 进程后备份整个数据目录。不要让多台设备同时编辑云端副本中的 SQLite 文件；WAL 不提供跨设备文件同步。',
        'f4.tag': '保留你的副本。',
        'cli.title': '会输出 JSON 的命令行',
        'cli.body': 'Taskly 的每一项操作都有稳定的 JSON 命令行——脚本化、管道传递、交给 AI 代理。稳定的退出码、结构化输出，毫无意外。',
        'cli.tag': '为自动化而生。',
        'lists.title': '井井有条的列表',
        'lists.body': '将工作、生活与创意分入各自着色的列表，互不干扰。',
        'release.eyebrow': '发布',
        'release.title': '三大桌面，一个核心。',
        'release.subtitle': 'Taskly 覆盖 macOS、Windows 与 Linux——一个 Racket 核心、一个 Glaze web 宿主、一个 JSON 命令行，数据是单个本地 SQLite 文件。桌面应用可下载安装；命令行目前需从源码运行。',
        'r1.title': '一个宿主 · 一个核心',
        'r1.body': '同一套 web 界面在各平台的系统 webview 里运行，全部规划逻辑在一个 Racket CS 核心里，经类型化路由调用。',
        'r2.title': '应用内更新 · 三平台',
        'r2.body': '启动时静默检查 + 设置里手动检查。后端验证 Ed25519 签名的更新清单并下载产物，宿主负责安装——绝不碰你的数据。',
        'r3.title': '命令行',
        'r3.body': '每个规划方法都能在命令行调用，JSON 输出与退出码稳定，与应用共用同一个核心和数据库。',
        'r4.title': '源码可用 · BUSL-1.1',
        'r4.body': '源码以 BUSL-1.1 提供，每个版本发布四年后转为 MIT。数据格式与命令行都是成文的契约。',
        'cta.download': '从 Releases 下载',
        'cta.download-mac': '下载 macOS 版',
        'cta.download-win': '下载 Windows 版',
        'cta.download-linux': '下载 Linux 版',
        'cta.all-releases': '全部版本',
        'cta.manual': '阅读手册',
        'release.note': '每个版本都带 SHA256SUMS 与签名更新清单；macOS 包为 ad-hoc 签名，预览版被 Gatekeeper 拦截属预期——不要关闭系统防护，请核对校验和并使用可信构建（`/Applications/taskly.app`）。',
        'footer.changelog': '更新日志',
        'footer.feedback': '问题反馈',
        'footer.license': 'AGPL-3.0 协议。'
    }
};

const pageMetadata = {
    en: {
        title: 'Taskly — Organize your life',
        description: 'Taskly is a local-first planning tool: Inbox, Today, Upcoming, projects, deadlines and repeating tasks, with a JSON command line for scripts and agents. One Racket core drives a single web host on macOS, Windows and Linux; your data stays in one local SQLite file.'
    },
    zh: {
        title: 'Taskly — 简洁专注的任务管理器',
        description: 'Taskly 是一款本地优先的规划工具：收件箱、今天、即将到来、项目、截止日期和重复任务，并配有面向脚本与 agent 的 JSON 命令行。一个 Racket 核心驱动 macOS、Windows 与 Linux 上的同一个 web 宿主；数据是单个本地 SQLite 文件。'
    }
};

function readLanguageOverride() {
    try {
        const saved = localStorage.getItem(LANGUAGE_OVERRIDE_KEY);
        return saved === 'zh' || saved === 'en' ? saved : null;
    } catch (_) {
        return null;
    }
}

function detectBrowserLanguage() {
    const locale = (navigator.languages && navigator.languages[0]) || navigator.language || '';
    if (!locale) return 'zh';
    return String(locale).toLowerCase().startsWith('zh') ? 'zh' : 'en';
}

function initLanguageSwitcher() {
    // Clean up the ambiguous legacy value once the new policy is active.
    try { localStorage.removeItem(LEGACY_LANGUAGE_KEY); } catch (_) { /* private mode */ }

    const override = readLanguageOverride();
    applyLanguage(override || detectBrowserLanguage(), false);

    // Follow a live OS/browser language change only while the user has not made
    // an explicit choice on this site.
    window.addEventListener('languagechange', () => {
        if (!readLanguageOverride()) {
            applyLanguage(detectBrowserLanguage(), false);
        }
    });
}

window.setLanguage = function (lang) {
    if (lang !== 'zh' && lang !== 'en') return;
    applyLanguage(lang, true);
};

function applyLanguage(lang, persist) {
    if (persist) {
        try { localStorage.setItem(LANGUAGE_OVERRIDE_KEY, lang); } catch (_) { /* private mode */ }
    }

    document.documentElement.lang = lang === 'zh' ? 'zh-CN' : 'en';
    document.documentElement.dataset.language = lang;

    // Dictionary pass (index.html): data-i18n keys resolved against the
    // table, set as textContent — no HTML injection path.
    document.querySelectorAll('[data-i18n]').forEach(el => {
        const key = el.getAttribute('data-i18n');
        const text = i18n[lang] && i18n[lang][key];
        if (text) el.textContent = text;
    });
    document.querySelectorAll('[data-i18n-alt]').forEach(el => {
        const text = i18n[lang] && i18n[lang][el.getAttribute('data-i18n-alt')];
        if (text) el.setAttribute('alt', text);
    });
    const themeBtn = document.getElementById('theme-btn');
    if (themeBtn && i18n[lang] && i18n[lang]['nav.theme']) {
        themeBtn.setAttribute('aria-label', i18n[lang]['nav.theme']);
    }

    // Attribute pass (manual.html): per-element data-en/data-zh.
    // - Leaf elements (no element children): set innerText directly.
    // - Elements with inline markup in their data-* attribute (e.g. <code>,
    //   <strong>): the attribute is author-controlled and safe to render as
    //   innerHTML, so we use that path to support mixed text+markup.
    document.querySelectorAll('[data-en], [data-zh]').forEach(el => {
        const text = el.getAttribute('data-' + lang);
        if (!text) return;

        const hasElementChildren = Array.from(el.children).some(c => c.nodeType === 1);
        if (!hasElementChildren) {
            el.innerText = text;
        } else if (/<\w/.test(text)) {
            el.innerHTML = text;
        }
    });

    const currentLangLabel = document.getElementById('current-lang-label');
    if (currentLangLabel && translations[lang]) {
        currentLangLabel.innerText = translations[lang];
    }

    const metadata = pageMetadata[lang];
    if (metadata) {
        document.title = metadata.title;
        const description = document.querySelector('meta[name="description"]');
        if (description) description.setAttribute('content', metadata.description);
    }
}
