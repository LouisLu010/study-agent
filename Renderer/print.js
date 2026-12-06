/*
 * 汇编排版成 PDF：Swift 调用 window.StudyRenderer.renderPrint(doc)，等图片都加载完再返回。
 * doc：{ title, subtitle, includeAnswers, questions: [{ label, content, answer, answerLabel, group }] }
 * group 是整理时定的组名，可以为空。
 * 分页、页眉页脚由 Swift 的 UIPrintPageRenderer 处理。
 */
(function () {
  'use strict';

  const R = window.StudyRenderer;

  function waitForImages(root, timeout) {
    const pending = Array.from(root.querySelectorAll('img')).filter((img) => !img.complete);
    if (!pending.length) return Promise.resolve();
    const all = Promise.all(pending.map((img) => new Promise((resolve) => {
      img.addEventListener('load', resolve, { once: true });
      img.addEventListener('error', resolve, { once: true });
    })));
    let timer;
    return Promise.race([all, new Promise((resolve) => { timer = setTimeout(resolve, timeout); })])
      .finally(() => clearTimeout(timer));
  }

  function buildPrintHTML(doc) {
    const esc = R.escapeHTML;
    const questions = doc.questions || [];
    let html = '<h1 class="print-title">' + esc(doc.title || '') + '</h1>';
    if (doc.subtitle) html += '<p class="print-subtitle">' + esc(doc.subtitle) + '</p>';
    let group = '';
    questions.forEach((q, i) => {
      // 整理时模型按知识点或年份分了组：组名变了就印一个组标题，题号接着往下编。
      if (q.group && q.group !== group) {
        html += '<h2 class="print-group">' + esc(q.group) + '</h2>';
      }
      group = q.group || '';
      html += '<section class="print-question">' +
        '<div class="print-label">' + (i + 1) + '．' + esc(q.label || '') + '</div>' +
        (q.content ? R.renderMarkdown(q.content) : '<p class="print-missing">（未能获取原文）</p>') +
        '<div class="print-space"></div></section>';
    });
    const hasAnswers = questions.map((q) => !!(q.answer && q.answer.trim()));
    if (doc.includeAnswers && questions.length) {
      html += '<section class="print-answers"><h2>答案与解析</h2>';
      questions.forEach((q, i) => {
        html += '<div class="print-answer"><div class="print-label">' + (i + 1) + '．' + esc(q.label || '') +
          (hasAnswers[i] && q.answerLabel ? '<span class="print-kind">' + esc(q.answerLabel) + '</span>' : '') + '</div>' +
          (hasAnswers[i] ? R.renderMarkdown(q.answer) : '<p class="print-missing">（暂无答案）</p>') + '</div>';
      });
      html += '</section>';
    }
    return html;
  }

  async function renderPrint(doc) {
    document.body.classList.add('print');
    const root = document.getElementById('content');
    root.innerHTML = buildPrintHTML(doc);
    const badFormula = root.querySelector('.katex-error') || root.querySelector('.math-pending');
    if (badFormula) throw new Error('公式无法按 LaTeX 排版，请检查题目或答案中的公式：' + badFormula.textContent);
    if (doc.includeAnswers && (doc.questions || []).some((q) => !q.answer || !q.answer.trim())) {
      throw new Error('答案尚未补齐，请补全后重试，或关闭附答案选项。');
    }
    // 先触发布局，否则 fonts.ready 可能还是插入题目之前已经完成的 Promise。
    root.getBoundingClientRect();
    await Promise.all([
      waitForImages(root, 15000),
      document.fonts ? document.fonts.ready : Promise.resolve(),
    ]);
    if (Array.from(root.querySelectorAll('img')).some((img) => !img.complete || img.naturalWidth === 0)) {
      throw new Error('题目或答案中的图片未能完整加载，请重新获取后再生成 PDF。');
    }
    // 字体加载完成后再排版，避免用替代字体测量上下标和分式。
    await new Promise((resolve) => {
      // iOS 的屏幕外 WebView 可能暂停动画帧，字体就绪后仍须允许打印继续。
      const timer = setTimeout(resolve, 250);
      window.requestAnimationFrame(() => window.requestAnimationFrame(() => { clearTimeout(timer); resolve(); }));
    });
    if (document.fonts) await document.fonts.ready;
    return Math.ceil(root.getBoundingClientRect().height);
  }

  R.renderPrint = renderPrint;
  R.buildPrintHTML = buildPrintHTML;
})();
