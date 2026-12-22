/*
 * Docent 讲解面板渲染器
 * Markdown（markdown-it）+ LaTeX（KaTeX）+ 代码高亮（highlight.js）+ SVG + Mermaid + 行内 HTML，
 * 所有 HTML 经 DOMPurify 清洗。Swift 通过 window.Chat 推送消息，网页通过 bridge 回传事件。
 */
(() => {
  'use strict';

  // ---------------------------------------------------------------- 通信

  function post(message) {
    try {
      window.webkit.messageHandlers.bridge.postMessage(message);
    } catch (_) {
      console.log('[bridge]', message);
    }
  }

  window.addEventListener('error', (e) => post({ type: 'log', message: `${e.message} @${e.lineno}` }));

  // ---------------------------------------------------------------- 工具

  const esc = (s) => String(s ?? '')
    .replace(/&/g, '&amp;').replace(/</g, '&lt;').replace(/>/g, '&gt;')
    .replace(/"/g, '&quot;').replace(/'/g, '&#39;');

  function boundedCache(limit) {
    const map = new Map();
    return {
      get: (k) => map.get(k),
      set(k, v) {
        if (map.size >= limit) map.delete(map.keys().next().value);
        map.set(k, v);
      },
    };
  }

  const prefersDark = window.matchMedia('(prefers-color-scheme: dark)');

  /** 界面文案：中英成对，按 App 设置的语言选择。 */
  const t = (zh, en) => (state.meta.lang === 'en' ? en : zh);

  // ---------------------------------------------------------------- 数学公式保护
  // 在 Markdown 解析前把公式替换成占位符，避免 _ * \ 等字符被 Markdown 误解析；
  // 代码块与行内代码中的内容保持原样。

  // 占位符用 Unicode 私用区的两个字符包住编号：正文里几乎不会出现，Markdown 也不会处理它们。
  // 写成转义序列：直接写字符的话，编辑器里看不见，很容易被误删。
  const PH_OPEN = '\uE000';
  const PH_CLOSE = '\uE001';
  const PH_RE = /\uE000(\d+)\uE001/g;
  const MATH_ENVS = new Set([
    'equation', 'align', 'aligned', 'gather', 'gathered', 'multline', 'split', 'alignat',
    'eqnarray', 'cases', 'matrix', 'pmatrix', 'bmatrix', 'vmatrix', 'Vmatrix', 'array',
  ]);

  /**
   * 逐行跟踪代码块围栏（``` 或 ~~~）。fence 是当前打开的围栏（没有时为 null），返回这一行之后的围栏，
   * 以及这一行是否属于代码块（开、闭围栏的那一行也算）。
   * 闭合的围栏要和打开的是同一种字符、不短于它，而且那一行只有围栏。
   * 公式保护、裸 SVG 补围栏、流式切块三处共用它，保证对“哪里是代码”的判断一致。
   */
  function fenceStep(line, fence) {
    if (fence) {
      const close = /^\s*(`{3,}|~{3,})\s*$/.exec(line);
      const closes = !!close && close[1][0] === fence[0] && close[1].length >= fence.length;
      return { fence: closes ? null : fence, code: true };
    }
    const open = /^\s*(`{3,}|~{3,})/.exec(line);
    return open ? { fence: open[1], code: true } : { fence: null, code: false };
  }

  function protectMath(src, store) {
    const lines = src.split('\n');
    const out = [];
    let buffer = [];
    let fence = null;
    const flush = () => {
      if (buffer.length) out.push(protectInline(buffer.join('\n'), store));
      buffer = [];
    };
    for (const line of lines) {
      const step = fenceStep(line, fence);
      fence = step.fence;
      if (step.code) {
        // 代码块开始前，先处理掉前面攒下的正文（已经在代码块里时 buffer 是空的）
        flush();
        out.push(line);
      } else {
        buffer.push(line);
      }
    }
    flush();
    return out.join('\n');
  }

  // ---------------------------------------------------------------- 裸 SVG 补成代码块
  // 模型偶尔不写 ```svg 直接输出 <svg>。Markdown 的 HTML 块遇到空行就结束，
  // 后半截会被当成段落甚至缩进代码块，图因此断掉；这里先把整段 <svg>…</svg> 包进代码块。

  function fenceRawSvg(src) {
    if (!/<svg[\s>]/i.test(src)) return src;
    const lines = src.split('\n');
    const out = [];
    let fence = null;
    for (let i = 0; i < lines.length; i++) {
      const line = lines[i];
      const step = fenceStep(line, fence);
      fence = step.fence;
      if (step.code) {
        out.push(line);
        continue;
      }
      const start = /^(\s*)(<\?xml[^>]*>\s*)?<svg[\s>]/i.exec(line);
      if (!start) {
        out.push(line);
        continue;
      }
      // 找到对应的 </svg>；还没输出完（流式）时一直包到末尾
      const indent = start[1];
      const body = [];
      let rest = null;
      let j = i;
      for (; j < lines.length; j++) {
        const close = lines[j].search(/<\/svg>/i);
        if (close !== -1) {
          body.push(lines[j].slice(0, close + 6));
          rest = lines[j].slice(close + 6);
          break;
        }
        body.push(lines[j]);
      }
      out.push(indent + '```svg', ...body.map((l) => l.replace(/^\s*$/, '')), indent + '```');
      if (rest && rest.trim()) out.push(indent + rest.trim());
      i = j;
    }
    return out.join('\n');
  }

  function placeholder(store, tex, display) {
    store.push({ tex, display });
    return PH_OPEN + (store.length - 1) + PH_CLOSE;
  }

  function protectInline(text, store) {
    let res = '';
    let i = 0;
    const n = text.length;
    while (i < n) {
      const c = text[i];

      if (c === '\\') {
        const nx = text[i + 1];
        if (nx === '[' || nx === '(') {
          const close = nx === '[' ? '\\]' : '\\)';
          const end = text.indexOf(close, i + 2);
          if (end !== -1) {
            res += placeholder(store, text.slice(i + 2, end), nx === '[');
            i = end + 2;
            continue;
          }
        }
        if (text.startsWith('\\begin{', i)) {
          const m = /^\\begin\{([a-zA-Z]+)(\*?)\}/.exec(text.slice(i, i + 40));
          if (m && MATH_ENVS.has(m[1])) {
            const endTag = `\\end{${m[1]}${m[2]}}`;
            const end = text.indexOf(endTag, i);
            if (end !== -1) {
              res += placeholder(store, text.slice(i, end + endTag.length), true);
              i = end + endTag.length;
              continue;
            }
          }
        }
        res += c + (nx ?? '');
        i += 2;
        continue;
      }

      if (c === '`') {
        let j = i;
        while (text[j] === '`') j++;
        const ticks = text.slice(i, j);
        let k = text.indexOf(ticks, j);
        while (k !== -1 && text[k + ticks.length] === '`') k = text.indexOf(ticks, k + ticks.length + 1);
        if (k !== -1) {
          res += text.slice(i, k + ticks.length);
          i = k + ticks.length;
        } else {
          res += ticks;
          i = j;
        }
        continue;
      }

      if (c === '$') {
        if (text[i + 1] === '$') {
          const end = text.indexOf('$$', i + 2);
          if (end !== -1) {
            res += placeholder(store, text.slice(i + 2, end), true);
            i = end + 2;
          } else {
            res += '$$';
            i += 2;
          }
          continue;
        }
        const next = text[i + 1];
        if (next && !/\s/.test(next)) {
          let j = i + 1;
          while (j < n) {
            const cj = text[j];
            if (cj === '\\') { j += 2; continue; }
            if (cj === '\n' && text[j + 1] === '\n') { j = n; break; }
            if (cj === '$') break;
            j++;
          }
          if (j < n && text[j] === '$' && !/\s/.test(text[j - 1]) && !/\d/.test(text[j + 1] || '')) {
            res += placeholder(store, text.slice(i + 1, j), false);
            i = j + 1;
            continue;
          }
        }
        res += c;
        i++;
        continue;
      }

      res += c;
      i++;
    }
    return res;
  }

  const mathCache = boundedCache(2000);

  function renderTex(tex, display) {
    const key = (display ? 'D:' : 'I:') + tex;
    let html = mathCache.get(key);
    if (html === undefined) {
      try {
        html = katex.renderToString(tex.trim(), {
          displayMode: display,
          throwOnError: false,
          strict: 'ignore',
          trust: false,
          output: 'htmlAndMathml',
        });
      } catch (_) {
        html = `<code class="math-error">${esc(tex)}</code>`;
      }
      mathCache.set(key, html);
    }
    return html;
  }

  // ---------------------------------------------------------------- Markdown

  const md = window.markdownit({ html: true, linkify: true, breaks: true, typographer: false });
  const highlightCache = boundedCache(400);

  function highlight(code, lang) {
    const key = lang + '\u0000' + code;
    let html = highlightCache.get(key);
    if (html === undefined) {
      html = esc(code);
      if (lang && hljs.getLanguage(lang)) {
        try { html = hljs.highlight(code, { language: lang, ignoreIllegals: true }).value; } catch (_) { /* 保持纯文本 */ }
      }
      highlightCache.set(key, html);
    }
    return html;
  }

  const ICON_COPY = '<svg class="ui-icon" viewBox="0 0 16 16" aria-hidden="true"><rect x="5.25" y="5.25" width="8.25" height="8.25" rx="1.75" fill="none" stroke="currentColor" stroke-width="1.25"/><path d="M10.5 2.75H4.25a1.5 1.5 0 0 0-1.5 1.5v6.25" fill="none" stroke="currentColor" stroke-width="1.25" stroke-linecap="round"/></svg>';
  const ICON_EXPAND = '<svg class="ui-icon" viewBox="0 0 16 16" aria-hidden="true"><path d="M9.5 2.75h3.75v3.75M6.5 13.25H2.75V9.5M13.25 2.75 9 7M2.75 13.25 7 9" fill="none" stroke="currentColor" stroke-width="1.3" stroke-linecap="round" stroke-linejoin="round"/></svg>';
  const ICON_CHECK = '<svg viewBox="0 0 16 16" aria-hidden="true"><path d="M3.5 8.5 6.5 11.5 12.5 4.5" fill="none" stroke="currentColor" stroke-width="1.5" stroke-linecap="round" stroke-linejoin="round"/></svg>';

  const LANG_LABELS = { js: 'javascript', ts: 'typescript', py: 'python', sh: 'shell', zsh: 'shell', bash: 'shell', yml: 'yaml', md: 'markdown', tex: 'latex' };

  /** @param lazy 先放纯文字，`highlightLazily` 时才高亮（图下面折叠着的源码）。 */
  function codeBlock(code, lang, { preview = false, lazy = false } = {}) {
    const label = LANG_LABELS[lang] || lang || 'text';
    const actions = [
      preview ? `<button type="button" class="ghost-btn" data-action="preview">${t('预览', 'Preview')}</button>` : '',
      `<button type="button" class="icon-btn" data-action="copy-code" title="${t('复制', 'Copy')}">${ICON_COPY}</button>`,
    ].join('');
    return `<div class="code-block"><div class="code-head"><span class="code-lang">${esc(label)}</span>` +
      `<span class="code-actions">${actions}</span></div>` +
      (lazy ? `<pre><code class="hljs" data-lang="${esc(lang)}">${esc(code)}</code></pre></div>`
        : `<pre><code class="hljs">${highlight(code, lang)}</code></pre></div>`);
  }

  /**
   * 图下面的「源码」平时折叠着，很少有人点开；一张 SVG 高亮后有几百个节点，几十张图就是几万个，
   * 占内存、拖慢排版。所以点开时才高亮。
   */
  function highlightLazily(details) {
    for (const code of details.querySelectorAll('code[data-lang]')) {
      code.innerHTML = highlight(code.textContent, code.dataset.lang);
      code.removeAttribute('data-lang');
    }
  }

  function expandButton() {
    return `<button type="button" class="icon-btn figure-expand" data-action="expand-figure" title="${t('放大查看', 'Enlarge')}" aria-label="${t('放大查看', 'Enlarge')}">${ICON_EXPAND}</button>`;
  }

  md.renderer.rules.fence = (tokens, idx, options, env) => {
    const token = tokens[idx];
    const info = token.info ? md.utils.unescapeAll(token.info).trim() : '';
    const lang = (info.split(/\s+/)[0] || '').toLowerCase();
    const code = token.content.replace(/\n$/, '');

    if (lang === 'mermaid') {
      return `<div class="mermaid-block" data-state="pending"><div class="mermaid-canvas"></div>${expandButton()}` +
        `<details class="figure-source"><summary>${t('源码', 'Source')}</summary>${codeBlock(code, 'mermaid', { lazy: true })}</details></div>`;
    }
    const looksLikeSvg = /^\s*(<\?xml[^>]*>\s*)?<svg[\s>]/i.test(code);
    if (lang === 'svg' || (looksLikeSvg && ['', 'xml', 'html'].includes(lang))) {
      // 只取 <svg>…</svg> 本身，代码块里前后多写的说明文字不影响画图
      const start = code.search(/<svg[\s>]/i);
      const end = code.toLowerCase().lastIndexOf('</svg>');
      const complete = start !== -1 && end > start;
      let canvas;
      if (complete) {
        canvas = `<div class="svg-canvas">${code.slice(start, end + 6)}</div>`;
      } else if (env && env.streaming) {
        canvas = `<div class="svg-canvas pending"><span class="figure-hint">${t('正在绘制…', 'Drawing…')}</span></div>`;
      } else {
        canvas = `<div class="svg-canvas pending"><span class="figure-hint error">${t('图表输出不完整', 'Diagram incomplete')}</span></div>`;
      }
      return `<figure class="svg-figure">${canvas}${complete ? expandButton() : ''}` +
        `<details class="figure-source"${complete || (env && env.streaming) ? '' : ' open'}><summary>${t('源码', 'Source')}</summary>${codeBlock(code, 'xml', { lazy: true })}</details></figure>`;
    }
    return codeBlock(code, lang, { preview: lang === 'html' });
  };

  // 链接统一交给 App 处理（外部链接用系统浏览器打开）
  const defaultLinkOpen = md.renderer.rules.link_open || ((tokens, idx, options, env, self) => self.renderToken(tokens, idx, options));
  md.renderer.rules.link_open = (tokens, idx, options, env, self) => {
    tokens[idx].attrSet('target', '_blank');
    return defaultLinkOpen(tokens, idx, options, env, self);
  };

  // ---------------------------------------------------------------- 清洗

  // <use> 默认会被 DOMPurify 去掉；SVG 最终以 <img> 显示（不加载外部资源、不执行脚本），
  // 这里放行它，但只允许引用同一张图里的元素（href="#id"）。
  const PURIFY_CONFIG = {
    FORCE_BODY: true,
    ADD_TAGS: ['use'],
    ADD_ATTR: ['target'],
    FORBID_TAGS: ['script', 'iframe', 'object', 'embed', 'form', 'link', 'meta', 'base', 'frame', 'frameset'],
    FORBID_ATTR: ['autofocus'],
  };

  DOMPurify.addHook('uponSanitizeAttribute', (node, data) => {
    if (node.nodeName.toLowerCase() === 'use' && /^(xlink:)?href$/i.test(data.attrName) && !/^#/.test(data.attrValue || '')) {
      data.keepAttr = false;
    }
    // DOMPurify 会删掉和 document 属性同名的 id（防止网页脚本拿错对象），模型给箭头起名 open、head 时，
    // <marker> 就没了 id，图里的箭头全部消失。SVG 最终隔离成图片显示，碰不到页面，id 一律保留
    if (data.attrName === 'id' && node.namespaceURI === 'http://www.w3.org/2000/svg') data.forceKeepAttr = true;
  });

  // ---------------------------------------------------------------- DOM 后处理

  const NO_LINKIFY = 'code, pre, a, .katex, svg, kbd, button, summary, h1, h2, h3, h4, h5, h6, .math-error';
  const PAGE_RE = /第\s*(\d{1,4})\s*(?:[-–—~～至到]\s*(\d{1,4})\s*)?页|\b(?:[Pp]age|[Ss]lide|[Pp]\.)\s?(\d{1,4})\b/g;

  function textNodes(root, rejectSelector) {
    const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT, {
      acceptNode(node) {
        const parent = node.parentElement;
        if (rejectSelector && parent && parent.closest(rejectSelector)) return NodeFilter.FILTER_REJECT;
        return NodeFilter.FILTER_ACCEPT;
      },
    });
    const nodes = [];
    while (walker.nextNode()) nodes.push(walker.currentNode);
    return nodes;
  }

  // ---------------------------------------------------------------- 录音问答的链接（v2.3）
  // 回答里的 [mm:ss] 跳到录音的这个时间；「课件名 第 N 页」打开那份课件。只有一份课件时，单写的“第 N 页”也算它的。

  const TIME_RE = /\[(\d{1,2}):(\d{2})(?::(\d{2}))?(?:\s*[-–—~～]\s*\d{1,2}:\d{2}(?::\d{2})?)?\]/g;
  const escapeRe = (s) => s.replace(/[.*+?^${}()|[\]\\]/g, '\\$&');
  let deckRe = null;
  let deckReKey = '';

  /** 「课件名」后面跟着页码（第 N 页、page N、p. N、slide N），中间可以有引号、逗号、空格；前面的引号也算进链接，括号才成对。 */
  function deckPattern() {
    const decks = state.meta.decks || [];
    const key = decks.map((d) => d.title).join('\n');
    if (key !== deckReKey) {
      deckReKey = key;
      const titles = decks.map((d, i) => ({ t: d.title, i })).filter((d) => d.t).sort((a, b) => b.t.length - a.t.length);
      deckRe = titles.length
        ? new RegExp(`[「『《“"‘']?(${titles.map((d) => escapeRe(d.t)).join('|')})[\\s」』》”"'’,，:：、的]*(?:第\\s*(\\d{1,4})\\s*页|(?:[Pp]age|[Ss]lide|[Pp]\\.)\\s?(\\d{1,4})\\b)`, 'g')
        : null;
    }
    return deckRe;
  }

  /** 把一个文字节点里匹配 `re` 的部分换成链接；`make(match)` 返回链接元素或 null（不换）。 */
  function linkify(node, re, make) {
    const text = node.nodeValue;
    re.lastIndex = 0;
    if (!re.test(text)) return;
    re.lastIndex = 0;
    const frag = document.createDocumentFragment();
    let last = 0;
    let m;
    while ((m = re.exec(text))) {
      const a = make(m);
      if (!a) continue;
      frag.append(text.slice(last, m.index));
      a.textContent = m[0];
      frag.append(a);
      last = m.index + m[0].length;
    }
    if (last === 0) return;
    frag.append(text.slice(last));
    node.replaceWith(frag);
  }

  function linkifyLecture(root) {
    const duration = state.meta.duration || 0;
    const decks = state.meta.decks || [];
    for (const node of textNodes(root, NO_LINKIFY)) {
      linkify(node, TIME_RE, (m) => {
        const time = m[3] !== undefined ? +m[1] * 3600 + +m[2] * 60 + +m[3] : +m[1] * 60 + +m[2];
        if (time > duration + 5) return null;
        const a = document.createElement('a');
        a.className = 'time-ref';
        a.dataset.time = String(time);
        a.title = t('从这里播放', 'Play from here');
        return a;
      });
    }
    const re = deckPattern();
    if (re) {
      for (const node of textNodes(root, NO_LINKIFY)) {
        linkify(node, re, (m) => {
          const index = decks.findIndex((d) => d.title === m[1]);
          const page = parseInt(m[2] || m[3], 10);
          if (index < 0 || !page || page > decks[index].pageCount) return null;
          return deckLink(index, page);
        });
      }
    }
    if (decks.length === 1) {
      for (const node of textNodes(root, NO_LINKIFY)) {
        linkify(node, PAGE_RE, (m) => {
          const page = parseInt(m[1] || m[3], 10);
          return page && page <= decks[0].pageCount ? deckLink(0, page) : null;
        });
      }
    }
  }

  function deckLink(index, page) {
    const a = document.createElement('a');
    a.className = 'page-ref';
    a.dataset.deck = String(index);
    a.dataset.page = String(page);
    a.title = t(`打开「${state.meta.decks[index].title}」第 ${page} 页`, `Open “${state.meta.decks[index].title}” at page ${page}`);
    return a;
  }

  function linkifyPages(root) {
    if (state.meta.mode === 'lecture') {
      linkifyLecture(root);
      return;
    }
    const total = state.meta.pageCount || 0;
    if (!total) return;
    for (const node of textNodes(root, NO_LINKIFY)) {
      const text = node.nodeValue;
      PAGE_RE.lastIndex = 0;
      if (!PAGE_RE.test(text)) continue;
      PAGE_RE.lastIndex = 0;
      const frag = document.createDocumentFragment();
      let last = 0;
      let m;
      while ((m = PAGE_RE.exec(text))) {
        const page = parseInt(m[1] || m[3], 10);
        if (!page || page > total) continue;
        frag.append(text.slice(last, m.index));
        const a = document.createElement('a');
        a.className = 'page-ref';
        a.dataset.page = String(page);
        a.title = t(`跳转到第 ${page} 页`, `Go to page ${page}`);
        a.textContent = m[0];
        frag.append(a);
        last = m.index + m[0].length;
      }
      if (last === 0) continue;
      frag.append(text.slice(last));
      node.replaceWith(frag);
    }
  }

  function restoreMath(root, store) {
    for (const node of textNodes(root, null)) {
      const text = node.nodeValue;
      if (!text.includes(PH_OPEN)) continue;
      const tpl = document.createElement('template');
      tpl.innerHTML = text.split(PH_RE).map((part, i) => {
        if (i % 2 === 0) return esc(part);
        const item = store[+part];
        return item ? renderTex(item.tex, item.display) : '';
      }).join('');
      node.replaceWith(tpl.content);
    }
    // 落在属性（如图片 alt）里的占位符还原为原始 TeX
    for (const el of root.querySelectorAll('[alt], [title]')) {
      for (const attr of ['alt', 'title']) {
        const v = el.getAttribute(attr);
        if (v && v.includes(PH_OPEN)) el.setAttribute(attr, v.replace(PH_RE, (_, i) => store[+i]?.tex ?? ''));
      }
    }
  }

  /**
   * 用 XML 规则序列化：outerHTML 按 HTML 规则输出，&nbsp;、未声明的 xlink: 前缀等
   * 在 SVG 图片里都是语法错误，整张图会加载失败。
   */
  function svgMarkup(svg) {
    try {
      return new XMLSerializer().serializeToString(svg);
    } catch (_) {
      if (!svg.getAttribute('xmlns')) svg.setAttribute('xmlns', 'http://www.w3.org/2000/svg');
      return svg.outerHTML;
    }
  }

  /** 修正错位（svg-tidy.js）后的图，按原文缓存：流式输出时整条回答反复重建，不重复量。 */
  const figureCache = boundedCache(60);

  /** 打开对话时先攒下全部的图，等所有消息都放进页面后一起量、一起显示（`flushFigures`）；平时为 null，立即处理。 */
  let deferredFigures = null;

  function showFigure(img, figure) {
    if (figure.width) img.style.width = figure.width;
    if (figure.ratio) img.style.aspectRatio = figure.ratio;
    img.src = figure.src;
  }

  /** 一组 {svg, img, source} → 原文到成品的对照表。 */
  function tidyFigures(jobs) {
    const figures = new Map();
    const fresh = [];
    for (const job of jobs) {
      if (figures.has(job.source)) continue;
      figures.set(job.source, figureCache.get(job.source));
      if (!figures.get(job.source)) fresh.push(job);
    }
    window.tidySvgs(fresh.map((job) => job.svg));
    for (const { svg, source } of fresh) {
      const width = svg.getAttribute('width');
      const viewBox = (svg.getAttribute('viewBox') || '').trim().split(/[\s,]+/).map(Number);
      const natural = svgSize(svg);
      const figure = { src: 'data:image/svg+xml;charset=utf-8,' + encodeURIComponent(svgMarkup(svg)) };
      if (!width || /%$/.test(width)) {
        // 没有固定宽度：按 viewBox 的自然尺寸显示（不超过容器宽度）
        figure.width = viewBox.length === 4 && viewBox[2] > 0 ? `${Math.max(viewBox[2], 240)}px` : '100%';
      } else if (natural.width) {
        figure.width = `${natural.width}px`;
      }
      // 先占好位置，图片晚一点加载时下面的内容不会跳
      if (natural.width && natural.height) figure.ratio = `${natural.width} / ${natural.height}`;
      figures.set(source, figure);
      figureCache.set(source, figure);
    }
    return figures;
  }

  /** 每张 SVG 在 WebKit 里都是一个独立的小文档（实测 50 张约 26 MB）：打开旧对话时，图快滚到才加载。 */
  const nearView = new IntersectionObserver((items) => {
    for (const item of items) {
      if (!item.isIntersecting) continue;
      nearView.unobserve(item.target);
      loadFigure(item.target);
    }
  }, { rootMargin: '1500px 0px' });

  /** 还没加载的图 → 它的内容。 */
  const waiting = new WeakMap();

  function loadFigure(img) {
    const figure = waiting.get(img);
    if (!figure) return;
    waiting.delete(img);
    img.src = figure.src;
  }

  function flushFigures(jobs) {
    if (!jobs.length) return;
    const figures = tidyFigures(jobs);
    for (const { img, source } of jobs) {
      const figure = figures.get(source);
      if (!figure.ratio) { showFigure(img, figure); continue; }
      img.style.width = figure.width;
      img.style.aspectRatio = figure.ratio;
      waiting.set(img, figure);
      nearView.observe(img);
    }
  }

  // SVG 统一转换为 <img>：样式与脚本被完全隔离，不会影响页面
  function isolateSvgs(root) {
    for (const svg of Array.from(root.querySelectorAll('svg'))) {
      if (svg.parentElement && svg.parentElement.closest('svg')) continue;
      // 代码块、图表按钮上的界面图标保持内联，才能跟随文字颜色
      if (svg.classList.contains('ui-icon') && svg.parentElement && svg.parentElement.matches('button[data-action]')) {
        svg.querySelectorAll('style').forEach((style) => style.remove());
        continue;
      }
      const img = document.createElement('img');
      img.className = 'svg-image';
      img.alt = 'SVG';
      const job = { svg, img, source: svgMarkup(svg) };
      if (deferredFigures) {
        deferredFigures.push(job);
      } else {
        showFigure(img, tidyFigures([job]).get(job.source));
      }
      if (!svg.closest('.svg-canvas')) {
        const wrap = document.createElement('span');
        wrap.className = 'svg-inline';
        wrap.append(img);
        svg.replaceWith(wrap);
      } else {
        svg.replaceWith(img);
      }
    }
    // SVG 之外的 <style> 一律移除
    for (const style of Array.from(root.querySelectorAll('style'))) style.remove();
  }

  function wrapTables(root) {
    for (const table of Array.from(root.querySelectorAll('table'))) {
      if (table.parentElement && table.parentElement.classList.contains('table-wrap')) continue;
      const wrap = document.createElement('div');
      wrap.className = 'table-wrap';
      table.replaceWith(wrap);
      wrap.append(table);
    }
  }

  function renderMarkdown(src, { pageLinks = true, streaming = false } = {}) {
    const store = [];
    const protectedSrc = protectMath(fenceRawSvg(String(src || '').replace(/\r\n?/g, '\n')), store);
    const html = DOMPurify.sanitize(md.render(protectedSrc, { streaming }), PURIFY_CONFIG);
    const tpl = document.createElement('template');
    tpl.innerHTML = html;
    const root = tpl.content;
    isolateSvgs(root);
    wrapTables(root);
    if (pageLinks) linkifyPages(root);
    restoreMath(root, store);
    applyCachedMermaid(root);
    return root;
  }

  // ---------------------------------------------------------------- Mermaid（按需加载）

  const mermaidCache = boundedCache(100);
  let mermaidLoader = null;
  let mermaidFrame = null;
  let mermaidSeq = 0;

  function mermaidTheme() { return prefersDark.matches ? 'dark' : 'default'; }

  /**
   * Mermaid 在隐藏的独立页面（iframe）里运行，只把画好的 SVG 拿回来。它画每张图都要往页面里插样式表、反复量文字，
   * 直接在对话页面里画时，整个对话的样式每次都要重算：几万个节点的对话里一张要 80–190 毫秒，独立页面里只要 13 毫秒。
   * 用同一份 style.css，语言、字号也跟着对话页面（`matchPage`），量出来的文字大小才一致。
   */
  function loadMermaid() {
    if (!mermaidLoader) {
      const frame = document.createElement('iframe');
      frame.setAttribute('aria-hidden', 'true');
      frame.tabIndex = -1;
      frame.style.cssText = 'position: fixed; left: -10000px; top: 0; width: 900px; height: 600px; border: 0; visibility: hidden; pointer-events: none;';
      frame.srcdoc = '<!DOCTYPE html><html><head><link rel="stylesheet" href="style.css"></head><body></body></html>';
      mermaidFrame = frame;
      mermaidLoader = new Promise((resolve, reject) => {
        const failed = () => reject(new Error('Mermaid failed to load'));
        frame.onerror = failed;
        frame.onload = () => {
          const doc = frame.contentDocument;
          const script = doc.createElement('script');
          script.src = new URL('vendor/mermaid.min.js', location.href).href;
          script.onload = () => resolve(frame.contentWindow.mermaid);
          script.onerror = failed;
          doc.head.append(script);
        };
        document.body.append(frame);
      });
    }
    return mermaidLoader;
  }

  /** 语言会影响引号、箭头等符号用哪种字体，宽度不同。 */
  function matchPage() {
    const from = document.documentElement, to = mermaidFrame.contentDocument.documentElement;
    to.lang = from.lang;
    to.style.cssText = from.style.cssText;
    mermaidFrame.contentDocument.body.className = document.body.classList.contains('serif') ? 'serif' : '';
  }

  /** 与界面一致的配色：浅色底上用陶土橙描边的浅色节点，深色模式对应一套暗色。 */
  function mermaidConfig() {
    const dark = prefersDark.matches;
    return {
      startOnLoad: false,
      securityLevel: 'strict',
      theme: 'base',
      fontFamily: '-apple-system, "PingFang SC", sans-serif',
      themeVariables: dark ? {
        darkMode: true,
        background: '#262624',
        fontSize: '14px',
        primaryColor: '#3a2d27',
        primaryBorderColor: '#d97757',
        primaryTextColor: '#f0eee7',
        secondaryColor: '#283240',
        tertiaryColor: '#30302e',
        lineColor: '#9a978e',
        textColor: '#f0eee7',
        edgeLabelBackground: '#262624',
        clusterBkg: '#2c2b29',
        clusterBorder: '#4a4945',
        noteBkgColor: '#3a3423',
        noteBorderColor: '#c99a2e',
        noteTextColor: '#f0eee7',
      } : {
        background: '#ffffff',
        fontSize: '14px',
        primaryColor: '#fbeae3',
        primaryBorderColor: '#d97757',
        primaryTextColor: '#1f1e1d',
        secondaryColor: '#e6eef8',
        tertiaryColor: '#f3f1ea',
        lineColor: '#8f8c84',
        textColor: '#1f1e1d',
        edgeLabelBackground: '#faf9f5',
        clusterBkg: '#f7f6f2',
        clusterBorder: '#e3e0d7',
        noteBkgColor: '#f8f0dc',
        noteBorderColor: '#c99a2e',
        noteTextColor: '#1f1e1d',
      },
    };
  }

  /**
   * 修正模型最常写错的 Mermaid 语法，只在原文解析失败时使用：
   * 流程图节点、连线文字里有括号等符号却没加引号；把时序图的 “A --> B: 文字” 写进流程图；
   * 思维导图的普通文字里出现括号（会被当成节点形状）。
   */
  function repairMermaid(source) {
    const lines = source.split('\n');
    const head = (lines.find((l) => l.trim() && !l.trim().startsWith('%%')) || '').trim().toLowerCase();
    if (/^(graph|flowchart)\b/.test(head)) {
      return lines.map((line, i) => {
        const trimmed = line.trim();
        if (i === 0 || !trimmed || trimmed.startsWith('%%') || /^(classDef|class|style|linkStyle|click)\b/.test(trimmed)) return line;
        let fixed = line.replace(/^(\s*)(\S+)\s*(-->|---|==>|-\.->)\s*([^:|\n]+?)\s*:\s*(.+)$/, '$1$2 $3|$5| $4');
        fixed = fixed.replace(/(-->|---|==>|-\.->)\s*end\b/g, '$1 End').replace(/^(\s*)end(\s*(?:-->|---|==>|-\.->))/, '$1End$2');
        return quoteFlowLabels(fixed);
      }).join('\n');
    }
    if (/^mindmap\b/.test(head)) {
      const shape = /^[\w-]*(\(\(.*\)\)|\(.*\)|\[.*\]|\{\{.*\}\}|\)\).*\(\(|\).*\()$/;
      return lines.map((line, i) => {
        const trimmed = line.trim();
        if (i === 0 || !trimmed || trimmed.startsWith('::') || trimmed.startsWith('%%') || shape.test(trimmed)) return line;
        return line.replace(/\(/g, '（').replace(/\)/g, '）');
      }).join('\n');
    }
    return source;
  }

  function quoteFlowLabels(line) {
    const quote = (s) => {
      const text = s.trim();
      return /^".*"$/.test(text) ? s : `"${text.replace(/"/g, '#quot;')}"`;
    };
    const pairs = { '[': ']', '(': ')', '{': '}' };
    let out = '';
    let i = 0;
    while (i < line.length) {
      const c = line[i];
      if (c === '|') {
        const end = line.indexOf('|', i + 1);
        if (end > i + 1) {
          out += '|' + quote(line.slice(i + 1, end)) + '|';
          i = end + 1;
          continue;
        }
      }
      // 节点形状：紧跟在节点 ID 后面；[[、[(、((、{{、[/ 等特殊形状保持原样
      if (pairs[c] && i > 0 && /[\p{L}\p{N}_]/u.test(line[i - 1]) && !/[[({/\\>"]/.test(line[i + 1] || '')) {
        let depth = 0;
        let j = i;
        for (; j < line.length; j++) {
          if (line[j] === c) depth++;
          else if (line[j] === pairs[c] && --depth === 0) break;
        }
        if (j < line.length) {
          out += c + quote(line.slice(i + 1, j)) + pairs[c];
          i = j + 1;
          continue;
        }
      }
      out += c;
      i++;
    }
    return out;
  }

  function mermaidSource(block) {
    const code = block.querySelector('.figure-source code');
    return code ? code.textContent : '';
  }

  function applyCachedMermaid(root) {
    for (const block of root.querySelectorAll('.mermaid-block')) {
      const cached = mermaidCache.get(mermaidTheme() + '\u0000' + mermaidSource(block));
      if (cached) {
        block.querySelector('.mermaid-canvas').innerHTML = cached;
        block.dataset.state = 'done';
      }
    }
  }

  // mermaid.render 不能并发：同时画几张图（比如重新打开带历史的对话）时，只有第一张能画出来，
  // 其余都会报错。所有绘制排成一队，依次进行。
  let mermaidQueue = Promise.resolve();

  function renderMermaidIn(root, streaming) {
    const blocks = Array.from(root.querySelectorAll('.mermaid-block[data-state="pending"]'));
    if (!blocks.length) return;
    if (streaming) {
      for (const b of blocks) b.querySelector('.mermaid-canvas').innerHTML = `<span class="figure-hint">${t('回答完成后绘制图表…', 'Diagram renders when the answer finishes…')}</span>`;
      return;
    }
    mermaidQueue = mermaidQueue.then(() => drawMermaid(blocks)).catch(() => {});
  }

  /** 改动 change 前后，视野里的内容保持在原处（WebKit 不会自己补偿上面内容的高度变化）；跟随底部时仍停在底部。 */
  function keepingPlace(change) {
    const anchor = state.follow ? null : Array.from($thread.children).find((el) => el.getBoundingClientRect().bottom > 0);
    const before = anchor && anchor.getBoundingClientRect().bottom;
    change();
    if (state.follow) scrollToBottom();
    else if (anchor) {
      const moved = anchor.getBoundingClientRect().bottom - before;
      if (Math.abs(moved) > 0.5) window.scrollBy(0, moved);
    }
  }

  async function renderMermaid(mermaid, source) {
    const key = mermaidTheme() + '\u0000' + source;
    const cached = mermaidCache.get(key);
    if (cached) return cached;
    let svg;
    // 画图时留在独立页面里的临时节点，画完或出错后都清掉
    const clear = () => mermaidFrame.contentDocument.body.replaceChildren();
    try {
      ({ svg } = await mermaid.render(`mmd-${++mermaidSeq}`, source));
    } catch (e) {
      // 常见的语法问题（节点文字里的括号等）自动修正后再试一次
      const repaired = repairMermaid(source);
      if (repaired === source) throw e;
      clear();
      ({ svg } = await mermaid.render(`mmd-${++mermaidSeq}`, repaired));
    } finally {
      clear();
    }
    mermaidCache.set(key, svg);
    return svg;
  }

  async function drawMermaid(blocks) {
    let mermaid;
    try {
      mermaid = await loadMermaid();
    } catch (_) {
      // 文案在显示时取，跟随当前语言（加载失败的 Promise 会一直缓存着）
      for (const b of blocks) b.querySelector('.mermaid-canvas').innerHTML = `<span class="figure-hint error">${t('图表组件加载失败', 'Mermaid failed to load')}</span>`;
      return;
    }
    matchPage();
    mermaid.initialize(mermaidConfig());
    // 每画一会儿就把画好的一批放进页面（一起放，只重新排版一次），再让出主线程，滚动和点按不会卡住
    let done = [];
    const show = () => {
      const batch = done.filter(({ block }) => block.isConnected && block.dataset.state === 'pending');
      done = [];
      if (batch.length) keepingPlace(() => { for (const item of batch) item.show(); });
    };
    let since = performance.now();
    // 打开对话时停在底部，从最后一张往前画
    for (const block of blocks.reverse()) {
      // 排队期间这条回答可能已经重新渲染过，旧节点不用再画
      if (!block.isConnected || block.dataset.state !== 'pending') continue;
      const canvas = block.querySelector('.mermaid-canvas');
      try {
        const svg = await renderMermaid(mermaid, mermaidSource(block));
        done.push({ block, show() { canvas.innerHTML = svg; block.dataset.state = 'done'; } });
      } catch (e) {
        done.push({ block, show() {
          canvas.innerHTML = `<span class="figure-hint error">${t('图表语法有误：', 'Diagram error: ')}${esc(String(e.message || e).split('\n')[0])}</span>`;
          block.dataset.state = 'error';
          block.querySelector('.figure-source').open = true;
        } });
      }
      if (performance.now() - since > 60) {
        show();
        await new Promise((resolve) => setTimeout(resolve, 0));
        since = performance.now();
      }
    }
    show();
  }

  // ---------------------------------------------------------------- 消息渲染

  const $thread = document.getElementById('thread');
  const $empty = document.getElementById('empty');

  // 公式优先在运算符处换行；矩阵等无法断行的内容缩放到可用宽度。
  // 新加入的公式在下一帧测量；面板宽度变化、字号变化与字体加载后全部重新测量，避免裁掉公式或横向滚动。
  // 流式输出时每次只有新内容里的公式需要测量：每帧重测整个对话的所有公式会和滚动抢主线程。
  let mathLayoutQueued = false;
  let mathLayoutAll = false;
  const mathLayoutPending = new Set();
  function scheduleMathLayout(formulas) {
    if (formulas) for (const formula of formulas) mathLayoutPending.add(formula);
    else mathLayoutAll = true;
    if (mathLayoutQueued) return;
    mathLayoutQueued = true;
    requestAnimationFrame(() => {
      mathLayoutQueued = false;
      const formulas = mathLayoutAll
        ? Array.from($thread.querySelectorAll('.katex'))
        : Array.from(mathLayoutPending).filter((formula) => formula.isConnected);
      mathLayoutAll = false;
      mathLayoutPending.clear();
      if (!formulas.length) return;
      for (const formula of formulas) formula.style.zoom = '1';
      const scales = formulas.map((formula) => {
        const container = formula.closest('.katex-display, td, th, p, li, .md');
        if (!container || !container.clientWidth) return 1;
        const style = getComputedStyle(container);
        const available = container.clientWidth - parseFloat(style.paddingLeft) - parseFloat(style.paddingRight);
        const width = Math.max(formula.scrollWidth, formula.getBoundingClientRect().width);
        return width > 0 && available > 0 ? Math.min(1, available / width) : 1;
      });
      formulas.forEach((formula, index) => { formula.style.zoom = String(scales[index]); });
    });
  }
  // 只关心宽度：回答变长时高度每帧都在变，不需要因此重测
  let threadWidth = 0;
  new ResizeObserver((entries) => {
    const width = entries[entries.length - 1].contentRect.width;
    if (Math.abs(width - threadWidth) < 0.5) return;
    threadWidth = width;
    scheduleMathLayout();
  }).observe($thread);
  new MutationObserver((records) => {
    const added = [];
    for (const record of records) {
      for (const node of record.addedNodes) {
        if (node.nodeType !== 1) continue;
        if (node.classList.contains('katex')) added.push(node);
        for (const formula of node.querySelectorAll('.katex')) added.push(formula);
      }
    }
    if (added.length) scheduleMathLayout(added);
  }).observe($thread, { childList: true, subtree: true });
  document.fonts.addEventListener('loadingdone', () => scheduleMathLayout());

  const state = {
    meta: { title: '', pageCount: 0, hasDocument: false },
    entries: new Map(),
    pending: new Map(),
    flushTimer: 0,
    stickToBottom: true,
    /** 输出时自动跟到底部。用户往上滚动后关闭，回到底部或点“跳到底部”后恢复。 */
    follow: true,
    animate: false,
  };

  const ICONS = {
    auto: '<svg viewBox="0 0 16 16" aria-hidden="true"><path d="M8 1.5 9.4 6 14 7.5 9.4 9 8 13.5 6.6 9 2 7.5 6.6 6Z" fill="currentColor"/></svg>',
    copy: ICON_COPY,
    retry: '<svg viewBox="0 0 16 16" aria-hidden="true"><path d="M13 8a5 5 0 1 1-1.6-3.7M13 2.5v3h-3" fill="none" stroke="currentColor" stroke-width="1.3" stroke-linecap="round" stroke-linejoin="round"/></svg>',
  };

  function splitThink(m) {
    let content = m.content || '';
    let reasoning = m.reasoning || '';
    const think = /^\s*<think>([\s\S]*?)(?:<\/think>|$)/.exec(content);
    if (think) {
      reasoning = (reasoning ? reasoning + '\n' : '') + think[1].trim();
      content = content.slice(think[0].length);
    }
    return { content, reasoning };
  }

  function formatTokens(n) {
    if (n == null) return '';
    return n >= 1000 ? (n / 1000).toFixed(n >= 100000 ? 0 : 1) + 'k' : String(n);
  }

  function renderUser(entry, m) {
    const meta = [];
    if (m.page) meta.push(`<a data-page="${m.page}">${t(`第 ${m.page} 页`, `Page ${m.page}`)}</a>`);
    if (m.auto) meta.push(`<span>${t('自动讲解', 'Auto-explain')}</span>`);
    entry.el.innerHTML =
      '<div class="user-wrap"><div class="bubble">' +
      (m.regionThumb
        ? `<a class="region-thumb" data-page="${m.regionPage}" title="${esc(t(`跳到第 ${m.regionPage} 页`, `Go to page ${m.regionPage}`))}"><img src="${m.regionThumb}" alt="${esc(t('框选区域', 'Selected area'))}"></a>`
        : '') +
      (m.regionPage
        ? `<div class="selection-quote region-quote"><span class="region-label">${t(`第 ${m.regionPage} 页的框选区域`, `Selected area on page ${m.regionPage}`)}</span>${m.selection ? '\n' + esc(m.selection) : ''}</div>`
        : (m.selection ? `<div class="selection-quote">${esc(m.selection)}</div>` : '')) +
      '<div class="md bubble-text"></div></div>' +
      (meta.length ? `<div class="msg-meta">${meta.join('<span class="dot">·</span>')}</div>` : '') +
      '</div>';
    entry.el.querySelector('.bubble-text').replaceChildren(renderMarkdown(m.content, { pageLinks: false }));
  }

  function buildAssistant(entry) {
    entry.el.innerHTML =
      `<details class="reasoning" hidden><summary><span class="reasoning-label">${t('思考过程', 'Thinking')}</span></summary><div class="reasoning-body"></div></details>` +
      '<div class="md content"></div>' +
      '<div class="msg-error" hidden></div>' +
      '<footer class="msg-foot" hidden></footer>';
    const details = entry.el.querySelector('.reasoning');
    details.querySelector('summary').addEventListener('click', () => { entry.userToggledReasoning = true; });
  }

  /**
   * 流式输出时整条回答会反复重建。把已经解码好的同一张 SVG 图片节点搬到新内容里，
   * 前面画好的图就不会随每次刷新闪烁、高度跳动。
   */
  function reuseImages(oldRoot, frag) {
    const old = new Map();
    for (const img of oldRoot.querySelectorAll('img.svg-image')) {
      if (!img.complete) continue;
      if (!old.has(img.src)) old.set(img.src, []);
      old.get(img.src).push(img);
    }
    if (!old.size) return;
    for (const img of frag.querySelectorAll('img.svg-image')) {
      const same = old.get(img.src);
      if (same && same.length) img.replaceWith(same.shift());
    }
  }

  // ---------------------------------------------------------------- 选中文字时不重建
  // 正在输出时，还在增长的那一块每次刷新都会重建，输出结束时整条回答还会重新渲染一次，重建会清掉选区，
  // 按住鼠标拖选到一半时起点所在的节点被换掉，也就选不下去了。所以按住鼠标时、选区落在要重建的部分时，
  // 先不动这部分（已经切好的块本来就不会重建），松开鼠标且选区移开或取消后一次补上。

  /** 因为有选区而暂时没有更新的回答。 */
  const held = new Set();
  /** 按下鼠标的位置（松开前）。 */
  let pressed = null;

  function selectionTouches(nodes) {
    const selection = window.getSelection();
    if (!selection || selection.isCollapsed || !selection.rangeCount) return false;
    const range = selection.getRangeAt(0);
    return nodes.some((node) => node.isConnected && range.intersectsNode(node));
  }

  /** container 里的这些节点现在能不能重建：在 container 里按着鼠标，或者选区碰到了它们，就先不动。 */
  function holding(container, nodes) {
    return (pressed && container.contains(pressed)) || selectionTouches(nodes);
  }

  let releaseQueued = false;
  function scheduleRelease() {
    if (!held.size || releaseQueued) return;
    releaseQueued = true;
    requestAnimationFrame(() => {
      releaseQueued = false;
      if (pressed) return;
      const entries = Array.from(held);
      held.clear();
      // 还碰着选区的会在 renderAssistant 里重新加回 held
      for (const entry of entries) {
        if (state.entries.get(entry.data.id) !== entry) continue;
        renderAssistant(entry, entry.revealing ? liveView(entry) : entry.data);
      }
      if (state.follow) scrollToBottom();
      updateJumpButton();
    });
  }

  document.addEventListener('selectionchange', () => { if (!pressed) scheduleRelease(); });

  // ---------------------------------------------------------------- 流式输出：按块增量渲染
  // 把正在输出的回答按顶层块（段落、列表、代码块、公式块、表格）切开：写完的块只渲染一次，之后 DOM 不再变；
  // 每次只重新渲染最后那个还在增长的块。开销不再随回答长度增长。输出结束后整篇重新渲染一次，
  // 兜住引用式链接这类跨块的写法，并画出 Mermaid 图。

  /** 这段文字里的代码块、独立公式、数学环境和裸 SVG 是否都已闭合（未闭合时不能在它后面切块）。 */
  function isClosed(text) {
    let fence = null;
    let display = false;
    let bracket = 0;
    let env = 0;
    let svg = 0;
    for (const line of text.split('\n')) {
      const step = fenceStep(line, fence);
      fence = step.fence;
      if (step.code) continue;
      const plain = line.replace(/`[^`]*`/g, ''); // 行内代码里的符号不算
      if ((plain.match(/\$\$/g) || []).length % 2) display = !display;
      // \\[2pt] 是公式里的换行，不是 \[
      bracket += (plain.match(/(?<!\\)\\\[/g) || []).length - (plain.match(/(?<!\\)\\\]/g) || []).length;
      for (const m of plain.matchAll(/\\(begin|end)\{([a-zA-Z]+)\*?\}/g)) {
        if (MATH_ENVS.has(m[2])) env += m[1] === 'begin' ? 1 : -1;
      }
      svg += (plain.match(/<svg[\s>]/gi) || []).length - (plain.match(/<\/svg>/gi) || []).length;
    }
    return !fence && !display && bracket <= 0 && env <= 0 && svg <= 0;
  }

  /**
   * 正在输出的文字里，最后一个还在增长的块从哪里开始（字符位置）；它之前的块都已写完。0 表示还不能切。
   * 块的边界取 markdown-it 顶层 token 的起始行；最后一行可能还没写完（例如单独一个 # 之后可能接着写成段落），
   * 从它开始的块不算。
   */
  function stableCut(src) {
    const lines = src.split('\n');
    if (lines.length < 3) return 0;
    let tokens;
    try {
      tokens = md.parse(src, { streaming: true });
    } catch (_) {
      return 0;
    }
    const last = lines.length - 1;
    const starts = [];
    for (const token of tokens) {
      if (token.level === 0 && token.nesting !== -1 && token.map && token.map[0] > 0 && token.map[0] < last) {
        starts.push(token.map[0]);
      }
    }
    for (let i = starts.length - 1; i >= 0; i--) {
      const prefix = lines.slice(0, starts[i]).join('\n');
      if (isClosed(prefix)) return prefix.length + 1;
    }
    return 0;
  }

  /** 把还在增长的那一块的节点从正文里取出来（用于复用其中的图片）。 */
  function takeLive(stream) {
    const frag = document.createDocumentFragment();
    for (const node of stream.live) frag.append(node);
    stream.live = [];
    return frag;
  }

  function appendCaret(frag) {
    const caret = document.createElement('span');
    caret.className = 'caret';
    const last = frag.lastElementChild;
    if (last && /^(P|LI|H[1-6])$/.test(last.tagName)) last.append(caret);
    else if (last && /^(UL|OL)$/.test(last.tagName) && last.lastElementChild) last.lastElementChild.append(caret);
    else frag.append(caret);
  }

  /** 返回 false 表示这次没有动（正在拖选或选区落在还在增长的那一块里，见「选中文字时不重建」）。 */
  function renderStreamingBody(entry, body, content) {
    let stream = entry.stream;
    if (stream && content.startsWith(stream.src) && holding(body, stream.live)) return false;
    if (!stream || !content.startsWith(stream.src)) {
      // 第一次增量渲染，或者内容不是在原来的基础上追加的（重新生成等）：从头来
      stream = entry.stream = { offset: 0, src: '', live: [] };
      const old = document.createDocumentFragment();
      old.append(...body.childNodes);
      stream.live = Array.from(old.childNodes);
    }
    let tail = content.slice(stream.offset);
    const cut = stableCut(tail);
    if (cut > 0) {
      const done = renderMarkdown(tail.slice(0, cut), { streaming: true });
      reuseImages(takeLive(stream), done);
      renderMermaidIn(done, true);
      body.append(done);
      stream.offset += cut;
      stream.src = content.slice(0, stream.offset);
      tail = tail.slice(cut);
    }
    const live = renderMarkdown(tail, { streaming: true });
    reuseImages(takeLive(stream), live);
    appendCaret(live);
    renderMermaidIn(live, true);
    stream.live = Array.from(live.childNodes);
    body.append(live);
    return true;
  }

  function renderAssistant(entry, m) {
    if (!entry.built) {
      buildAssistant(entry);
      entry.built = true;
    }
    const el = entry.el;
    const { content, reasoning } = splitThink(m);
    const thinking = m.streaming && !content.trim();
    const prev = entry.rendered || {};
    // 这次因为有选区而没有换掉的部分，记下的仍是上次显示的内容，下次再试
    let heldReasoning = false;
    let heldContent = false;

    // 思考过程
    const details = el.querySelector('.reasoning');
    if (reasoning.trim()) {
      details.hidden = false;
      if (reasoning !== prev.reasoning) {
        const reasoningBody = el.querySelector('.reasoning-body');
        if (prev.reasoning && reasoning.startsWith(prev.reasoning) && holding(reasoningBody, [reasoningBody])) heldReasoning = true;
        else reasoningBody.textContent = reasoning.trim();
      }
      el.querySelector('.reasoning-label').textContent = thinking ? t('正在思考…', 'Thinking…') : t('思考过程', 'Thinking');
      details.classList.toggle('live', thinking);
      if (!entry.userToggledReasoning) details.open = thinking;
    } else {
      details.hidden = true;
    }

    // 正文
    const body = el.querySelector('.content');
    if (content !== prev.content || m.streaming !== prev.streaming || m.status !== prev.status) {
      if (m.streaming && content.trim()) {
        heldContent = !renderStreamingBody(entry, body, content);
      } else if (prev.content && content.startsWith(prev.content) && holding(body, [body])) {
        // 输出结束时整条重新渲染会清掉这条回答里的选区：等选区取消后再渲染。光标先拿掉，不然看着像还在输出
        heldContent = true;
        if (!m.streaming) for (const caret of body.querySelectorAll('.caret')) caret.remove();
      } else {
        entry.stream = null;
        const frag = renderMarkdown(content, { streaming: m.streaming });
        reuseImages(body, frag);
        if (m.streaming && !reasoning.trim()) {
          const dots = document.createElement('div');
          dots.className = 'typing';
          dots.innerHTML = '<span></span><span></span><span></span>';
          frag.append(dots);
          // 读取课件、整理较早的对话、重新连接时的说明
          if (m.status) {
            const status = document.createElement('div');
            status.className = 'typing-status';
            status.textContent = m.status;
            frag.append(status);
          }
        }
        body.replaceChildren(frag);
        renderMermaidIn(body, m.streaming);
      }
      body.hidden = !content.trim() && !m.streaming;
    }

    // 错误
    const err = el.querySelector('.msg-error');
    if (m.error) {
      err.hidden = false;
      err.innerHTML = `<div class="error-text">${esc(m.error)}</div><button type="button" class="ghost-btn" data-action="retry">${ICONS.retry}${t('重试', 'Retry')}</button>`;
    } else {
      err.hidden = true;
    }

    // 底部操作
    const foot = el.querySelector('.msg-foot');
    if (!m.streaming && content.trim()) {
      const usage = [
        m.model ? esc(m.model) : '',
        m.usage ? `${t('输入', 'In')} ${formatTokens(m.usage.prompt)}` : '',
        m.usage && m.usage.cacheHit ? `${t('缓存', 'Cached')} ${formatTokens(m.usage.cacheHit)}` : '',
        m.usage && m.usage.cacheWrite ? `${t('写入缓存', 'Cache write')} ${formatTokens(m.usage.cacheWrite)}` : '',
        m.usage ? `${t('输出', 'Out')} ${formatTokens(m.usage.completion)}` : '',
      ].filter(Boolean).join(' · ');
      foot.hidden = false;
      foot.innerHTML =
        `<button type="button" class="icon-btn" data-action="copy-message" title="${t('复制', 'Copy')}">${ICONS.copy}</button>` +
        `<button type="button" class="icon-btn regenerate" data-action="regenerate" title="${t('重新生成', 'Regenerate')}">${ICONS.retry}</button>` +
        (m.stopped ? `<span class="tag">${t('已停止', 'Stopped')}</span>` : '') +
        (m.truncated && !m.stopped
          ? `<span class="tag">${t('达到长度上限', 'Length limit reached')}</span>` +
            `<button type="button" class="ghost-btn continue" data-action="continue">${t('继续生成', 'Continue')}</button>`
          : '') +
        (usage ? `<span class="usage">${usage}</span>` : '');
    } else {
      foot.hidden = true;
    }

    entry.rendered = {
      content: heldContent ? prev.content : content,
      reasoning: heldReasoning ? prev.reasoning : reasoning,
      streaming: heldContent ? prev.streaming : m.streaming,
      status: m.status,
    };
    if (heldContent || heldReasoning) held.add(entry);
  }

  function renderEntry(m) {
    let entry = state.entries.get(m.id);
    if (!entry) {
      const el = document.createElement('article');
      el.className = `msg ${m.role}${state.animate ? ' enter' : ''}`;
      el.dataset.id = m.id;
      entry = { el, data: m };
      state.entries.set(m.id, entry);
      $thread.append(el);
    }
    entry.data = m;
    if (m.role === 'user') {
      if (!entry.rendered || entry.rendered.content !== m.content || entry.rendered.thumb !== m.regionThumb) {
        renderUser(entry, m);
        entry.rendered = { content: m.content, thumb: m.regionThumb };
      }
      return;
    }
    const full = m.content || '';
    if (state.animate && !reduceMotion.matches && (m.streaming || entry.revealing)) {
      entry.shown = Math.min(entry.shown ?? 0, full.length);
      entry.revealing = true;
      renderAssistant(entry, liveView(entry));
      startReveal();
    } else {
      entry.shown = full.length;
      entry.revealing = false;
      renderAssistant(entry, m);
    }
  }

  // ---------------------------------------------------------------- 平滑显示
  // 网络按块到达，这里按帧逐步显示：积压越多走得越快，结束后迅速追平。

  const reduceMotion = window.matchMedia('(prefers-reduced-motion: reduce)');
  /** 两次渲染的最短间隔（ms）。渲染一次超过约 8ms 就拉长间隔，优先保证滚动帧率；变快后再缩回来。 */
  const REVEAL_MIN_INTERVAL = 30;
  const REVEAL_MAX_INTERVAL = 240;
  const reveal = { running: false, lastRender: 0, interval: REVEAL_MIN_INTERVAL };

  function liveView(entry) {
    const full = entry.data.content || '';
    return Object.assign({}, entry.data, {
      content: full.slice(0, entry.shown),
      streaming: entry.data.streaming || entry.shown < full.length,
    });
  }

  function startReveal() {
    if (reveal.running) return;
    reveal.running = true;
    requestAnimationFrame(revealTick);
  }

  function revealTick(now) {
    const due = now - reveal.lastRender >= reveal.interval;
    let active = false;
    let rendered = false;
    const started = performance.now();
    for (const entry of state.entries.values()) {
      if (!entry.revealing) continue;
      const full = entry.data.content || '';
      const backlog = full.length - entry.shown;
      if (backlog > 0) {
        let next = Math.min(full.length, entry.shown + Math.max(1, Math.ceil(backlog / (entry.data.streaming ? 16 : 5))));
        const code = full.charCodeAt(next - 1);
        if (code >= 0xd800 && code <= 0xdbff && next < full.length) next += 1;
        entry.shown = next;
      }
      if (!entry.data.streaming && entry.shown >= full.length) {
        entry.revealing = false;
        renderAssistant(entry, entry.data);
        rendered = true;
      } else {
        if (due) {
          renderAssistant(entry, liveView(entry));
          rendered = true;
        }
        active = true;
      }
    }
    if (due) {
      reveal.lastRender = now;
      const cost = performance.now() - started;
      if (cost > 8) reveal.interval = Math.min(reveal.interval * 1.5, REVEAL_MAX_INTERVAL);
      else if (cost < 4) reveal.interval = Math.max(reveal.interval * 0.85, REVEAL_MIN_INTERVAL);
    }
    // 只在内容变了的帧里写滚动位置：先渲染完（写），再读一次高度并滚到底
    if (rendered) {
      if (state.follow) scrollToBottom();
      updateJumpButton();
    }
    if (active) requestAnimationFrame(revealTick);
    else reveal.running = false;
  }

  // ---------------------------------------------------------------- 滚动

  const $jump = document.getElementById('jump');

  function distanceToBottom() {
    const doc = document.scrollingElement;
    return doc.scrollHeight - doc.scrollTop - window.innerHeight;
  }

  function scrollToBottom() {
    const doc = document.scrollingElement;
    doc.scrollTop = doc.scrollHeight;
  }

  function smoothScrollToBottom() {
    window.scrollTo({ top: document.scrollingElement.scrollHeight, behavior: reduceMotion.matches ? 'auto' : 'smooth' });
  }

  function updateJumpButton() {
    $jump.classList.toggle('visible', state.entries.size > 0 && distanceToBottom() > 240);
  }

  // 跟随底部由用户的操作决定，而不是每帧量一次离底部多远：
  // 往上滚（滚轮、触控板、键盘、拖滚动条）或按下鼠标拖选文字就不再跟随；往下滚回到底部、点“跳到底部”或发出新提问后恢复。
  function stopFollowing() { state.follow = false; }

  window.addEventListener('wheel', (e) => {
    if (e.deltaY < 0 && document.scrollingElement.scrollTop > 0) stopFollowing();
  }, { passive: true });

  window.addEventListener('keydown', (e) => {
    if (e.target instanceof Element && e.target.closest('input, textarea, [contenteditable]')) return;
    if (e.key === 'ArrowUp' || e.key === 'PageUp' || e.key === 'Home' || (e.key === ' ' && e.shiftKey)) stopFollowing();
  });

  // 按下鼠标（拖选文字）时不跟随：内容一变就滚到底，鼠标下的文字跟着变，选区会乱跳。
  // 松开时没有选中文字（只是点了一下按钮、链接）就恢复按下前的状态。
  let followBeforePress = false;
  document.addEventListener('mousedown', (e) => {
    if (e.button !== 0) return;
    pressed = e.target instanceof Node ? e.target : null;
    followBeforePress = state.follow;
    stopFollowing();
  }, true);
  window.addEventListener('mouseup', (e) => {
    if (e.button !== 0 || !pressed) return;
    pressed = null;
    if (window.getSelection().isCollapsed && followBeforePress) state.follow = true;
    scheduleRelease();
  }, true);

  let lastScroll = { top: 0, height: 0 };
  let scrollQueued = false;
  window.addEventListener('scroll', () => {
    const doc = document.scrollingElement;
    const top = doc.scrollTop;
    const height = doc.scrollHeight;
    // 内容没有变短、位置却往上走了：是用户在往上看（内容变短时浏览器会把位置往回收，那不算）
    if (top < lastScroll.top - 2 && height >= lastScroll.height) stopFollowing();
    else if (top > lastScroll.top && height - top - window.innerHeight < 16) state.follow = true;
    lastScroll = { top, height };
    if (scrollQueued) return;
    scrollQueued = true;
    requestAnimationFrame(() => { scrollQueued = false; updateJumpButton(); });
  }, { passive: true });

  $jump.addEventListener('click', () => {
    state.follow = true;
    smoothScrollToBottom();
  });

  function scheduleFlush() {
    if (state.flushTimer) return;
    state.flushTimer = setTimeout(flush, 16);
  }

  function flush() {
    state.flushTimer = 0;
    const forced = state.stickToBottom;
    if (forced) state.follow = true;
    for (const m of state.pending.values()) renderEntry(m);
    state.pending.clear();
    updateEmpty();
    if (forced) smoothScrollToBottom();
    else if (state.follow) scrollToBottom();
    state.stickToBottom = false;
    updateJumpButton();
  }

  // ---------------------------------------------------------------- 学习记录的分隔线
  // 学习记录覆盖到的那条消息后面画一条分隔线（v2.3）：上面的消息照常显示，只是不再随请求发送；
  // 点「查看」在原地展开记录的内容。meta.record = {through, count, text}，没有记录时为 null。

  const $recordDivider = document.createElement('div');
  $recordDivider.className = 'record-divider';
  $recordDivider.innerHTML = '<div class="record-line"><span class="record-label"></span>' +
    '<button type="button" class="ghost-btn" data-action="toggle-record"></button></div><div class="record-text md" hidden></div>';
  let recordShown = '';

  function placeRecordDivider() {
    const record = state.meta.record;
    const entry = record && state.entries.get(record.through);
    if (!entry) {
      $recordDivider.remove();
      return;
    }
    $recordDivider.querySelector('.record-label').textContent =
      t(`以上 ${record.count} 条已整理为学习记录`, `${record.count} earlier messages condensed into the study record`);
    const body = $recordDivider.querySelector('.record-text');
    $recordDivider.querySelector('[data-action="toggle-record"]').textContent = body.hidden ? t('查看', 'Show') : t('收起', 'Hide');
    if (!body.hidden && recordShown !== record.text) {
      body.replaceChildren(renderMarkdown(record.text, { pageLinks: false }));
      recordShown = record.text;
    }
    if (entry.el.nextSibling !== $recordDivider) entry.el.after($recordDivider);
  }

  function toggleRecord() {
    const body = $recordDivider.querySelector('.record-text');
    body.hidden = !body.hidden;
    recordShown = '';
    placeRecordDivider();
  }

  // ---------------------------------------------------------------- 空状态

  const SUGGESTIONS = [
    { action: 'explainPage', title: () => t('讲解本页', 'Explain page'), icon: 'M8 1.8 9.3 6.1 13.6 7.5 9.3 8.9 8 13.2 6.7 8.9 2.4 7.5 6.7 6.1Z' },
    { action: 'summary', title: () => t('总结课件', 'Summarize deck'), icon: 'M3 4h10M3 8h10M3 12h6' },
    { action: 'outline', title: () => t('知识框架', 'Concept map'), icon: 'M4 4h3v3H4zM9 9h3v3H9zM5.5 7v3.5H9' },
    { action: 'quiz', title: () => t('练习题', 'Practice questions'), icon: 'M3.5 8.5 6 11l6.5-6.5' },
  ];

  const suggestionIcon = (d) => `<svg viewBox="0 0 16 16" aria-hidden="true"><path d="${d}" fill="none" stroke="currentColor" stroke-width="1.4" stroke-linecap="round" stroke-linejoin="round"/></svg>`;

  let emptyHTML = '';

  function updateEmpty() {
    const isEmpty = state.entries.size === 0;
    $empty.hidden = !isEmpty;
    document.body.classList.toggle('is-empty', isEmpty);
    if (!isEmpty) {
      emptyHTML = '';
      return;
    }
    const html = emptyContent();
    if (html === emptyHTML) return;
    emptyHTML = html;
    $empty.innerHTML = html;
    replay($empty, 'show');
  }

  function replay(el, className) {
    el.classList.remove(className);
    void el.offsetWidth;
    el.classList.add(className);
  }

  const LECTURE_SUGGESTIONS = [
    { text: () => t('这节课讲了什么？', 'What did this lecture cover?'), icon: 'M3 4.5h10M3 8h10M3 11.5h6' },
    { text: () => t('老师强调了哪些重点和考点？', 'What did the lecturer stress as important?'), icon: 'M8 2.5 9.6 6l3.9.4-2.9 2.6.8 3.8L8 10.9l-3.4 1.9.8-3.8L2.5 6.4 6.4 6Z' },
    { text: () => t('有哪些作业、考试和截止日期？', 'Any homework, exams or deadlines?'), icon: 'M3 3.5h10v9H3zM3 6.5h10M6 2v3M10 2v3' },
  ];

  function lectureEmpty(meta) {
    if (!meta.hasDocument) {
      return `<div class="empty-icon">${ICONS.auto}</div><p>${t('选择一条录音，就这节课提问', 'Select a recording to ask about it')}</p>`;
    }
    const when = [];
    if (meta.date) {
      when.push(new Date(meta.date).toLocaleDateString(meta.lang === 'en' ? 'en-US' : 'zh-CN', { year: 'numeric', month: 'short', day: 'numeric' }));
    }
    if (meta.duration) {
      const s = Math.round(meta.duration);
      const h = Math.floor(s / 3600);
      const m = Math.floor((s % 3600) / 60);
      when.push(h ? t(`${h} 小时 ${m} 分钟`, `${h} h ${m} min`) : t(`${Math.max(1, m)} 分钟`, `${Math.max(1, m)} min`));
    }
    const head =
      `<div class="empty-icon">${ICONS.auto}</div>` +
      `<h2 class="deck-title">${esc(meta.title || t('这节课', 'This lecture'))}</h2>` +
      (when.length ? `<p class="deck-pages">${esc(when.join(' · '))}</p>` : '');
    if (meta.blocked) return head + `<p class="lecture-note">${esc(meta.blocked)}</p>`;
    return (
      head +
      '<div class="suggestions">' +
      LECTURE_SUGGESTIONS.map((s) => `<button type="button" class="suggestion" data-action="ask" data-text="${esc(s.text())}">${suggestionIcon(s.icon)}${esc(s.text())}</button>`).join('') +
      '</div>' +
      // 硬性原则第 2 条：说清楚提问时会发出什么
      `<p class="lecture-note">${t('提问时，这节课的转写、整理结果和相关课件的文字会发给模型。', 'Asking sends this lecture’s transcript, notes and related slide text to the model.')}</p>`
    );
  }

  function emptyContent() {
    const meta = state.meta;
    if (meta.mode === 'lecture') return lectureEmpty(meta);
    if (!meta.hasDocument) {
      return `<div class="empty-icon">${ICONS.auto}</div><p>${t('打开课件以开始', 'Open a deck to begin')}</p>`;
    }
    return (
      `<div class="empty-icon">${ICONS.auto}</div>` +
      // 标题用课件名，不用寒暄式的问句
      `<h2 class="deck-title">${esc(meta.title || t('当前课件', 'This deck'))}</h2>` +
      (meta.pageCount ? `<p class="deck-pages">${t(`共 ${meta.pageCount} 页`, `${meta.pageCount} pages`)}</p>` : '') +
      '<div class="suggestions">' +
      SUGGESTIONS.map((s) => `<button type="button" class="suggestion" data-action="quick" data-quick="${s.action}">${suggestionIcon(s.icon)}${s.title()}</button>`).join('') +
      '</div>'
    );
  }

  // ---------------------------------------------------------------- 图表放大

  /** 从 SVG 源码读出自然尺寸：优先 width/height（像素），否则用 viewBox。 */
  function svgSize(svg) {
    const viewBox = (svg.getAttribute('viewBox') || '').trim().split(/[\s,]+/).map(Number);
    const px = (v) => (v && /^\s*[\d.]+\s*(px)?\s*$/.test(v) ? parseFloat(v) : 0);
    let width = px(svg.getAttribute('width'));
    let height = px(svg.getAttribute('height'));
    if (viewBox.length === 4 && viewBox[2] > 0 && viewBox[3] > 0) {
      if (!width && !height) { width = viewBox[2]; height = viewBox[3]; }
      else if (!height) height = width * viewBox[3] / viewBox[2];
      else if (!width) width = height * viewBox[2] / viewBox[3];
    }
    return { width: width || 0, height: height || 0 };
  }

  function figurePayload(el) {
    const block = el.closest('.svg-figure, .mermaid-block');
    if (block && block.classList.contains('mermaid-block')) {
      const svg = block.dataset.state === 'done' && block.querySelector('.mermaid-canvas > svg');
      if (!svg) return null;
      return Object.assign({ kind: 'mermaid', markup: svg.outerHTML }, svgSize(svg));
    }
    const img = el.tagName === 'IMG' ? el : el.querySelector('img');
    if (!img || !img.complete) return null;
    if (img.classList.contains('svg-image')) {
      const comma = img.src.indexOf(',');
      let markup = '';
      try { markup = decodeURIComponent(img.src.slice(comma + 1)); } catch (_) { return null; }
      const doc = new DOMParser().parseFromString(markup, 'image/svg+xml');
      const svg = doc.documentElement;
      if (!svg || svg.nodeName.toLowerCase() !== 'svg') return null;
      return Object.assign({ kind: 'svg', src: img.src }, svgSize(svg));
    }
    return { kind: 'image', src: img.currentSrc || img.src, width: img.naturalWidth, height: img.naturalHeight };
  }

  function openFigure(el) {
    const payload = el && figurePayload(el);
    if (!payload) return;
    post(Object.assign({ type: 'figure', title: state.meta.title || '', lang: state.meta.lang || 'zh' }, payload));
  }

  // ---------------------------------------------------------------- 交互

  // toggle 不冒泡，用捕获；默认就展开的（图没画完整）放进页面时也会触发
  $thread.addEventListener('toggle', (e) => {
    if (e.target.open && e.target.matches('.figure-source')) highlightLazily(e.target);
  }, true);

  function flashButton(btn) {
    const original = btn.innerHTML;
    btn.innerHTML = ICON_CHECK;
    btn.classList.add('done');
    btn.disabled = true;
    setTimeout(() => { btn.innerHTML = original; btn.classList.remove('done'); btn.disabled = false; }, 1200);
  }

  document.addEventListener('click', (e) => {
    const timeLink = e.target.closest('[data-time]');
    if (timeLink) {
      e.preventDefault();
      post({ type: 'seek', time: parseFloat(timeLink.dataset.time) });
      return;
    }
    const pageLink = e.target.closest('[data-page]');
    if (pageLink) {
      e.preventDefault();
      if (pageLink.dataset.deck !== undefined) {
        post({ type: 'deckPage', deck: parseInt(pageLink.dataset.deck, 10), page: parseInt(pageLink.dataset.page, 10) });
      } else {
        post({ type: 'gotoPage', page: parseInt(pageLink.dataset.page, 10) });
      }
      return;
    }

    // 在引用块里拖选文字后松手也会触发 click：有选中的文字时不展开、收起
    const quote = e.target.closest('.selection-quote');
    if (quote && window.getSelection().isCollapsed) {
      quote.classList.toggle('expanded');
      return;
    }

    const btn = e.target.closest('[data-action]');
    if (!btn) {
      const figure = e.target.closest('.svg-canvas, .mermaid-block[data-state="done"] .mermaid-canvas, .md img');
      if (figure && window.getSelection().isCollapsed) openFigure(figure);
      return;
    }
    const article = btn.closest('.msg');
    const id = article && article.dataset.id;
    switch (btn.dataset.action) {
      case 'copy-code': {
        const code = btn.closest('.code-block').querySelector('pre code');
        post({ type: 'copy', text: code.textContent });
        flashButton(btn);
        break;
      }
      case 'copy-message': {
        const entry = state.entries.get(id);
        if (entry) post({ type: 'copy', text: splitThink(entry.data).content.trim() });
        flashButton(btn);
        break;
      }
      case 'preview': {
        const block = btn.closest('.code-block');
        let frame = block.querySelector('iframe');
        if (frame) {
          frame.remove();
          btn.textContent = t('预览', 'Preview');
        } else {
          frame = document.createElement('iframe');
          frame.className = 'html-preview';
          frame.setAttribute('sandbox', 'allow-scripts');
          frame.srcdoc = block.querySelector('pre code').textContent;
          block.append(frame);
          btn.textContent = t('收起', 'Hide');
        }
        break;
      }
      case 'expand-figure':
        openFigure(btn.closest('.svg-figure, .mermaid-block'));
        break;
      case 'retry':
        post({ type: 'retry', id });
        break;
      case 'regenerate':
        post({ type: 'regenerate', id });
        break;
      case 'continue':
        post({ type: 'continue', id });
        break;
      case 'quick':
        post({ type: 'quick', action: btn.dataset.quick });
        break;
      case 'ask':
        post({ type: 'ask', text: btn.dataset.text });
        break;
      case 'toggle-record':
        toggleRecord();
        break;
      default:
        break;
    }
  });

  // 右键：交给 App 弹出与界面统一的菜单
  document.addEventListener('contextmenu', (e) => {
    e.preventDefault();
    const link = e.target.closest('a[href]');
    const pageRef = e.target.closest('[data-page]');
    const timeRef = e.target.closest('[data-time]');
    const msg = e.target.closest('.msg');
    post({
      type: 'contextmenu',
      x: e.clientX,
      y: e.clientY,
      selection: String(window.getSelection() || '').trim(),
      link: link && !pageRef && !timeRef ? link.href : null,
      id: msg ? msg.dataset.id : null,
      role: msg ? (msg.classList.contains('assistant') ? 'assistant' : 'user') : null,
      page: pageRef ? parseInt(pageRef.dataset.page, 10) : null,
      deck: pageRef && pageRef.dataset.deck !== undefined ? parseInt(pageRef.dataset.deck, 10) : null,
      time: timeRef ? parseFloat(timeRef.dataset.time) : null,
    });
  });

  prefersDark.addEventListener('change', () => {
    for (const entry of state.entries.values()) {
      if (entry.data.role === 'assistant') {
        entry.rendered = null;
        entry.stream = null;
        renderAssistant(entry, entry.data);
      }
    }
  });

  function applyMeta() {
    if (state.meta.fontSize) document.documentElement.style.setProperty('--font-size', `${state.meta.fontSize}px`);
    document.body.classList.toggle('serif', !!state.meta.serif);
    document.documentElement.lang = state.meta.lang === 'en' ? 'en' : 'zh-CN';
    localizeChrome();
    scheduleMathLayout();
  }

  /** 页面里固定的控件（不随消息重建的）的文字，语言变了重新设。 */
  function localizeChrome() {
    $jump.setAttribute('aria-label', t('回到底部', 'Scroll to bottom'));
  }

  // ---------------------------------------------------------------- 对外接口

  window.Chat = {
    reset(payload) {
      clearTimeout(state.flushTimer);
      state.flushTimer = 0;
      state.pending.clear();
      state.entries.clear();
      $thread.replaceChildren();
      if (payload.meta) state.meta = Object.assign(state.meta, payload.meta);
      applyMeta();
      state.animate = false;
      nearView.disconnect();
      deferredFigures = [];
      try {
        for (const m of payload.messages || []) renderEntry(m);
      } finally {
        const jobs = deferredFigures;
        deferredFigures = null;
        flushFigures(jobs);
      }
      state.animate = true;
      emptyHTML = '';
      updateEmpty();
      placeRecordDivider();
      state.follow = true;
      scrollToBottom();
      replay($thread, 'fade');
      updateJumpButton();
    },
    upsert(m, { scroll = false } = {}) {
      state.pending.set(m.id, m);
      if (scroll) state.stickToBottom = true;
      scheduleFlush();
    },
    remove(id) {
      state.pending.delete(id);
      const entry = state.entries.get(id);
      if (entry) {
        state.entries.delete(id);
        entry.el.classList.add('leaving');
        setTimeout(() => {
          entry.el.remove();
          updateEmpty();
          placeRecordDivider();
        }, reduceMotion.matches ? 0 : 180);
      } else {
        updateEmpty();
      }
    },
    setMeta(meta) {
      state.meta = Object.assign(state.meta, meta);
      applyMeta();
      if (state.entries.size === 0) updateEmpty();
      placeRecordDivider();
    },
    renderMarkdown, // 便于调试
  };

  localizeChrome();
  updateEmpty();
  post({ type: 'ready' });
})();
