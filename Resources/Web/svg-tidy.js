/*
 * 修正模型画的 SVG 里最常见的错位（v2.4.2，plan.md #24）。模型写坐标时看不到成品，文字的宽度靠估，
 * 实测约七分之一的图有标签压在线上、文字出框或被画布裁掉。这里按真实的渲染结果量一遍，只做有把握的修正：
 *
 * 1. 线从文字中间穿过、框边压着文字、文字被别的形状盖住：文字提到最上层，加一圈底色的描边把线隔开；
 * 2. 单行文字比它的框略宽：收窄到框内；
 * 3. 文字或框超出画布：把画布放大到装得下；
 * 4. 没写字体：用界面的无衬线字体（SVG 默认是 Times）。
 *
 * 不移动任何东西：挪了一处，别处的对应关系就可能错。文字压着文字、整体排乱的图这里修不了。
 * 不调用模型，也不联网。window.tidySvgs(list) 直接改传入的元素，出错的那张原样不动。
 */
(() => {
  'use strict';

  const FONT = '-apple-system, "PingFang SC", Helvetica, sans-serif';
  /** 元素太多的图不处理，免得卡住界面。 */
  const MAX_ELEMENTS = 1500;
  const HIDDEN_PARENTS = 'defs, marker, pattern, clipPath, mask, symbol';
  const NS = 'http://www.w3.org/2000/svg';

  let host = null;

  /** 量尺寸用的容器。all: initial：不继承页面的字体、行高，和单独显示成图片时一致。 */
  function stage() {
    if (!host || !host.isConnected) {
      host = document.createElement('div');
      host.setAttribute('aria-hidden', 'true');
      host.style.cssText = 'all: initial; position: fixed; left: -10000px; top: 0; width: 800px; height: 0; overflow: hidden; visibility: hidden; pointer-events: none;';
      document.body.append(host);
    }
    return host;
  }

  /** 每张图单独放进一个影子 DOM：图里的 <style> 和 id 互不影响，也影响不到页面。 */
  function place(copy) {
    const cell = document.createElement('div');
    cell.attachShadow({ mode: 'open' }).append(copy);
    host.append(cell);
  }

  /**
   * 量尺寸用的副本。图最终以 <img> 显示，浏览器不会加载里面的外部资源；副本要放进页面才量得出来，
   * 所以先去掉会联网的东西（外部图片、样式里的 url 和 @import）。
   */
  function measurable(svg) {
    const copy = document.importNode(svg, true);
    copy.querySelectorAll('image, feImage, foreignObject, script, animate, animateTransform, animateMotion, set').forEach((n) => n.remove());
    const external = /url\(\s*(?!["']?#)[^)]*\)/gi;
    for (const style of copy.querySelectorAll('style')) {
      style.textContent = style.textContent.replace(/@import[^;]*;?/gi, '').replace(external, 'none');
    }
    for (const el of [copy, ...copy.querySelectorAll('*')]) {
      for (const attr of Array.from(el.attributes)) {
        if (/url\(/i.test(attr.value)) el.setAttribute(attr.name, attr.value.replace(external, 'none'));
        else if (/href$/i.test(attr.name) && !attr.value.startsWith('#')) el.removeAttribute(attr.name);
      }
    }
    return copy;
  }

  // ---------------------------------------------------------------- 几何

  /** 元素在画布坐标里的外框（算上各层 transform）。 */
  function boxOf(el, toCanvas) {
    let b;
    try { b = el.getBBox(); } catch (_) { return null; }
    const ctm = el.getScreenCTM();
    if (!b || !ctm || (!b.width && !b.height)) return null;
    const m = toCanvas.multiply(ctm);
    const xs = [], ys = [];
    for (const x of [b.x, b.x + b.width]) {
      for (const y of [b.y, b.y + b.height]) {
        xs.push(m.a * x + m.c * y + m.e);
        ys.push(m.b * x + m.d * y + m.f);
      }
    }
    return { left: Math.min(...xs), right: Math.max(...xs), top: Math.min(...ys), bottom: Math.max(...ys) };
  }

  /** 文字外框的上下含行距，收到字形大致占的范围。 */
  function glyphBox(b) {
    const h = b.bottom - b.top;
    return { left: b.left, right: b.right, top: b.top + h * 0.18, bottom: b.bottom - h * 0.2 };
  }

  const width = (b) => b.right - b.left;
  const height = (b) => b.bottom - b.top;
  const holds = (b, x, y) => x > b.left && x < b.right && y > b.top && y < b.bottom;
  const overlaps = (a, b, by) => Math.min(a.right, b.right) - Math.max(a.left, b.left) > by
    && Math.min(a.bottom, b.bottom) - Math.max(a.top, b.top) > by;

  /** 线条有没有从文字中间穿过。刚好盖在一段文字上的短线是有意划掉它，不算。 */
  function crosses(line, text) {
    const b = text.box;
    if (!overlaps(line.box, { left: b.left + 1, right: b.right - 1, top: b.top + 1, bottom: b.bottom - 1 }, -0.5)) return false;
    const inText = line.points().filter((p) => holds({ left: b.left + 1, right: b.right - 1, top: b.top + 1, bottom: b.bottom - 1 }, p.x, p.y)).length;
    if (!inText) return false;
    const strike = line.box.left >= b.left - 8 && line.box.right <= b.right + 8 && width(line.box) > width(b) * 0.6
      && height(line.box) <= height(b) * 1.6;
    return !strike;
  }

  /** 直线、折线、矩形、圆的顶点，直接按属性算；其他形状返回 null。圆角按直角算，差一点不影响判断。 */
  function corners(el, name) {
    const n = (key) => el[key].baseVal.value;
    if (name === 'line') return [{ x: n('x1'), y: n('y1') }, { x: n('x2'), y: n('y2') }];
    if (name === 'rect') {
      const x = n('x'), y = n('y'), w = n('width'), h = n('height');
      return [{ x, y }, { x: x + w, y }, { x: x + w, y: y + h }, { x, y: y + h }, { x, y }];
    }
    if (name === 'polyline' || name === 'polygon') {
      const points = Array.from(el.points, (p) => ({ x: p.x, y: p.y }));
      return name === 'polygon' && points.length ? points.concat(points[0]) : points;
    }
    if (name === 'circle' || name === 'ellipse') {
      const cx = n('cx'), cy = n('cy'), rx = n(name === 'circle' ? 'r' : 'rx'), ry = n(name === 'circle' ? 'r' : 'ry');
      return Array.from({ length: 49 }, (_, i) => ({ x: cx + rx * Math.cos(i * Math.PI / 24), y: cy + ry * Math.sin(i * Math.PI / 24) }));
    }
    return null;
  }

  /** 线条上每隔约 2.5 取一个点（画布坐标）。getPointAtLength 很慢（一条线约 2 毫秒），只有路径才用它。 */
  function samplePoints(el, name, toCanvas) {
    const ctm = el.getScreenCTM();
    if (!ctm) return [];
    const m = toCanvas.multiply(ctm);
    const { a, b, c, d, e, f } = m;
    const points = [];
    const add = (x, y) => points.push({ x: a * x + c * y + e, y: b * x + d * y + f });
    const vertices = corners(el, name);
    if (vertices) {
      for (let i = 1; i < vertices.length; i++) {
        const p = vertices[i - 1], q = vertices[i];
        const count = Math.min(400, Math.max(1, Math.ceil(Math.hypot(q.x - p.x, q.y - p.y) / 2.5)));
        for (let k = 0; k <= count; k++) add(p.x + (q.x - p.x) * k / count, p.y + (q.y - p.y) * k / count);
      }
      return points;
    }
    let length = 0;
    try { length = el.getTotalLength(); } catch (_) { return []; }
    const count = length ? Math.min(160, Math.ceil(length / 2.5)) : -1;
    for (let i = 0; i <= count; i++) {
      const p = el.getPointAtLength(length * i / count);
      add(p.x, p.y);
    }
    return points;
  }

  // ---------------------------------------------------------------- 颜色

  /** 计算后的颜色 → [r, g, b, a]；渐变、图案等认不出的返回 null。 */
  function color(value) {
    const m = /^rgba?\(([^)]+)\)$/.exec(value || '');
    if (!m) return null;
    const parts = m[1].split(/[\s,/]+/).filter(Boolean).map(Number);
    return parts.length >= 3 && parts.every((n) => !Number.isNaN(n)) ? [parts[0], parts[1], parts[2], parts[3] ?? 1] : null;
  }

  function hexColor(value) {
    const m = /^#([0-9a-f]{2})([0-9a-f]{2})([0-9a-f]{2})$/i.exec(value.trim());
    return m && m.slice(1).map((part) => parseInt(part, 16));
  }

  /** 明暗差（0–255）。 */
  const contrast = (a, b) => Math.abs([0.299, 0.587, 0.114].reduce((sum, k, i) => sum + k * (a[i] - b[i]), 0));

  /**
   * 文字下面的底色：从图框的底色开始，把托着这段文字的形状按先后叠上去。只算比文字宽的形状：
   * 压在文字下面的小圆点、箭头不是底色。渐变说不准，和文字颜色太接近的描上去反而看不清，都返回 null。
   */
  function backgroundOf(text, shapes) {
    const b = text.box, x = (b.left + b.right) / 2, y = (b.top + b.bottom) / 2;
    // 图没有自己的底色时，露出来的是图框的颜色（深色模式下是米白）
    let base = hexColor(getComputedStyle(document.documentElement).getPropertyValue('--figure-bg')) || [255, 255, 255];
    for (const shape of shapes) {
      if (!shape.filled || width(shape.box) < width(b) * 0.9 || !shape.contains(x, y)) continue;
      const fill = color(shape.style.fill);
      if (!fill) return null;
      let alpha = fill[3] * parseFloat(shape.style.fillOpacity || '1');
      for (let el = shape.el; el && el.nodeName.toLowerCase() !== 'svg'; el = el.parentElement) alpha *= parseFloat(getComputedStyle(el).opacity || '1');
      base = base.map((c, i) => Math.round(c + (fill[i] - c) * alpha));
    }
    const ink = color(text.style.fill);
    if (!ink || contrast(ink, base) < 60) return null;
    return '#' + base.map((c) => c.toString(16).padStart(2, '0')).join('');
  }

  // ---------------------------------------------------------------- 量

  function measure(copy) {
    const ctm = copy.getScreenCTM();
    if (!ctm) return null;
    const toCanvas = ctm.inverse();
    const visible = (el) => !el.closest(HIDDEN_PARENTS) && !el.closest('[clip-path], [mask]');
    const all = Array.from(copy.querySelectorAll('*'));
    const order = new Map(all.map((el, i) => [el, i]));

    const texts = [];
    Array.from(copy.querySelectorAll('text')).forEach((el, index) => {
      if (!visible(el) || !el.textContent.trim()) return;
      const box = boxOf(el, toCanvas);
      if (box) texts.push({ el, index, order: order.get(el), box: glyphBox(box), style: getComputedStyle(el), matrix: toCanvas.multiply(el.getScreenCTM()) });
    });

    const shapes = [], lines = [];
    for (const el of copy.querySelectorAll('rect, circle, ellipse, polygon, path, line, polyline')) {
      if (!visible(el)) continue;
      const style = getComputedStyle(el);
      if (style.display === 'none' || style.visibility === 'collapse' || parseFloat(style.opacity) === 0) continue;
      const box = boxOf(el, toCanvas);
      if (!box) continue;
      const name = el.nodeName.toLowerCase();
      const item = { el, name, box, style, order: order.get(el) };
      const closed = name !== 'line' && name !== 'polyline';
      item.filled = closed && style.fill !== 'none' && parseFloat(style.fillOpacity || '1') > 0;
      item.contains = (x, y) => {
        if (!holds(box, x, y)) return false;
        if (name === 'rect') return true;
        const inverse = toCanvas.multiply(el.getScreenCTM()).inverse();
        try { return el.isPointInFill(new DOMPoint(inverse.a * x + inverse.c * y + inverse.e, inverse.b * x + inverse.d * y + inverse.f)); } catch (_) { return false; }
      };
      if (closed) shapes.push(item);
      if (style.stroke !== 'none' && parseFloat(style.strokeWidth) > 0) {
        // 取点很慢，外框碰到文字的线才需要
        let points = null;
        item.points = () => (points = points || samplePoints(el, name, toCanvas));
        lines.push(item);
      }
    }
    return { texts, shapes, lines };
  }

  // ---------------------------------------------------------------- 修

  /** 分行的 <tspan> 各有自己的位置，整段收窄会乱。 */
  const singleLine = (el) => !Array.from(el.querySelectorAll('tspan')).some((s) => s.hasAttribute('x') || s.hasAttribute('dy') || s.hasAttribute('y'));

  /**
   * 单行文字比它的框略宽时，收窄后的左右两端（画布坐标）；不该收的返回 null。
   * 只认起点（居中的文字看中点）在框里、上下也在框里的文字：起点在框外的是旁边连线的标签，不属于这个框。
   */
  function fitted(text, shapes) {
    const { el, box, style, matrix } = text;
    if (Math.abs(matrix.b) > 0.01 || Math.abs(matrix.c) > 0.01 || !(matrix.a > 0) || !singleLine(el) || el.hasAttribute('textLength')) return null;
    const anchor = style.textAnchor;
    const at = anchor === 'middle' ? (box.left + box.right) / 2 : anchor === 'end' ? box.right : box.left;
    const middle = (box.top + box.bottom) / 2;
    const frame = shapes.filter((s) => s.name === 'rect' && at >= s.box.left && at <= s.box.right && middle > s.box.top && middle < s.box.bottom)
      .sort((a, b) => width(a.box) * height(a.box) - width(b.box) * height(b.box))[0]?.box;
    if (!frame || (box.left >= frame.left - 1 && box.right <= frame.right + 1)) return null;
    const pad = 5;
    const room = anchor === 'middle' ? 2 * (Math.min(at - frame.left, frame.right - at) - pad)
      : anchor === 'end' ? at - frame.left - pad : frame.right - at - pad;
    // 收得太窄会挤成一团，不如原样
    if (room / width(box) < 0.72) return null;
    const left = anchor === 'middle' ? at - room / 2 : anchor === 'end' ? at - room : at;
    return { left, right: left + room };
  }

  /** 提到最上层：连同外面各层 <g> 的 transform、样式一起带过去。 */
  function raise(text, svg) {
    let node = text;
    for (let parent = text.parentElement; parent && parent !== svg; parent = parent.parentElement) {
      const shell = parent.cloneNode(false);
      shell.removeAttribute('id');
      if (node === text) { text.replaceWith(document.createComment('')); }
      shell.append(node);
      node = shell;
    }
    svg.append(node);
  }

  function fixTexts(svg, found) {
    const originals = Array.from(svg.querySelectorAll('text'));
    const jobs = [];
    for (const text of found.texts) {
      const b = text.box;
      const original = originals[text.index];
      const fit = fitted(text, found.shapes);
      if (fit) {
        // textLength 用文字自己的坐标
        original.setAttribute('textLength', (width(fit) / text.matrix.a).toFixed(1));
        original.setAttribute('lengthAdjust', 'spacingAndGlyphs');
        // 收窄以后就在框里了，框边不再压着它
        Object.assign(b, fit);
      }
      // 和别的文字重叠：提到上面、加描边都会遮住另一段，两段都看不清，不动
      if (found.texts.some((other) => other !== text && overlaps(other.box, b, 1))) continue;
      const crossed = found.lines.some((line) => crosses(line, text));
      const covered = found.shapes.some((s) => s.filled && s.order > text.order && overlaps(s.box, b, 2)
        && [b.left + 2, (b.left + b.right) / 2, b.right - 2].some((x) => s.contains(x, (b.top + b.bottom) / 2)));
      if (crossed || covered) jobs.push({ text, original, crossed });
    }
    for (const { text, original, crossed } of jobs) {
      // 自己带描边的（空心字等）不改样子
      if (crossed && (text.style.stroke === 'none' || !parseFloat(text.style.strokeWidth))) {
        const halo = backgroundOf(text, found.shapes);
        if (halo) {
          original.style.setProperty('paint-order', 'stroke');
          original.style.setProperty('stroke', halo);
          original.style.setProperty('stroke-width', '4px');
          original.style.setProperty('stroke-linejoin', 'round');
        }
      }
      raise(original, svg);
    }
  }

  function growCanvas(svg, found) {
    const view = (svg.getAttribute('viewBox') || '').trim().split(/[\s,]+/).map(Number);
    if (view.length !== 4 || view.some(Number.isNaN) || !(view[2] > 0) || !(view[3] > 0)) return;
    const canvas = { left: view[0], top: view[1], right: view[0] + view[2], bottom: view[1] + view[3] };
    const grown = { ...canvas };
    // 曲线、直线伸出画布多半是有意的（函数图像），只看文字和框
    const content = found.texts.map((t) => t.box)
      .concat(found.shapes.filter((s) => ['rect', 'circle', 'ellipse'].includes(s.name)).map((s) => s.box));
    for (const b of content) {
      if (!overlaps(b, canvas, 0)) continue;
      if (b.left < canvas.left - 1) grown.left = Math.min(grown.left, b.left - 10);
      if (b.top < canvas.top - 1) grown.top = Math.min(grown.top, b.top - 10);
      if (b.right > canvas.right + 1) grown.right = Math.max(grown.right, b.right + 10);
      if (b.bottom > canvas.bottom + 1) grown.bottom = Math.max(grown.bottom, b.bottom + 10);
    }
    const w = width(grown), h = height(grown);
    // 超出很多的说明坐标本身就错了，硬放大只会让整张图变得很小
    if ((w === view[2] && h === view[3]) || w > view[2] * 1.5 || h > view[3] * 1.5) return;
    svg.setAttribute('viewBox', [grown.left, grown.top, w, h].map((n) => +n.toFixed(2)).join(' '));
    // 写了固定宽高的按同样的比例放大，图里的字保持原来的大小
    for (const [name, ratio] of [['width', w / view[2]], ['height', h / view[3]]]) {
      const m = /^\s*([\d.]+)\s*(px)?\s*$/.exec(svg.getAttribute(name) || '');
      if (m) svg.setAttribute(name, (parseFloat(m[1]) * ratio).toFixed(1));
    }
  }

  /** 先把所有图的副本放进页面，再一起量：整页只重新排版一次。打开有几十张图的对话时，逐张来会卡一秒多。 */
  window.tidySvgs = (list) => {
    const jobs = [];
    stage();
    for (const svg of list) {
      if (svg.namespaceURI !== NS || svg.querySelectorAll('*').length > MAX_ELEMENTS || !svg.querySelector('text')) continue;
      if (!svg.hasAttribute('font-family') && !/font-family/.test(svg.getAttribute('style') || '')) svg.setAttribute('font-family', FONT);
      try {
        const copy = measurable(svg);
        place(copy);
        jobs.push({ svg, copy });
      } catch (e) {
        console.warn('[svg-tidy]', e);
      }
    }
    for (const { svg, copy } of jobs) {
      try {
        const found = measure(copy);
        if (!found) continue;
        fixTexts(svg, found);
        growCanvas(svg, found);
      } catch (e) {
        console.warn('[svg-tidy]', e);
      }
    }
    host.replaceChildren();
  };
})();
