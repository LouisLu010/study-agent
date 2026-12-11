const test = require('node:test');
const assert = require('node:assert/strict');
const { createBrowser } = require('./helpers/browser.js');

function quiz(question, answer) {
  return '```quiz\n' + JSON.stringify({ questions: [{ type: 'number', question, answer }] }) + '\n```\n';
}

function submit(page, input) {
  page.root.querySelector('.quiz-input').value = input;
  page.root.querySelector('.quiz-submit').click();
}

function results(page) {
  return page.messages.filter((message) => message.name === 'quizResult').map((message) => message.body);
}

test('连续复习的独立渲染页面分别提交结果，第二题没有上一题答案', () => {
  const first = createBrowser();
  first.window.StudyRenderer.render(quiz('6×7 是多少？', 42), false);
  submit(first, '42');
  assert.equal(results(first).length, 1);
  assert.equal(results(first)[0].correct, true);
  assert.equal(first.root.querySelector('.quiz-input').disabled, true);

  const second = createBrowser();
  second.window.StudyRenderer.render(quiz('2×3 是多少？', 6), false);
  const input = second.root.querySelector('.quiz-input');
  assert.equal(input.value, '');
  assert.equal(input.disabled, false);
  assert.equal(second.root.querySelector('.quiz-submit').hidden, false);
  assert.equal(results(second).length, 0);
  submit(second, '6');
  assert.equal(results(second).length, 1);
  assert.equal(results(second)[0].question.question, '2×3 是多少？');
  assert.equal(results(second)[0].answer.input, '6');
  assert.equal(results(second)[0].correct, true);
  assert.equal(first.window.StudyRenderer.getOptions().state.c0.answers[0].input, '42');
});

test('同一消息在流式续写和最终渲染时保留已提交组件与答案', () => {
  const page = createBrowser();
  const markdown = quiz('6×7 是多少？', 42);
  page.window.StudyRenderer.render(markdown + '\n后续', true, { state: {} });
  submit(page, '42');
  const component = page.root.querySelector('.quiz');
  page.window.StudyRenderer.render(markdown + '\n后续说明', true);
  assert.ok(page.root.querySelector('.quiz') === component);
  page.window.StudyRenderer.render(markdown + '\n后续说明。', false);
  assert.ok(page.root.querySelector('.quiz') === component);
  assert.equal(page.root.querySelector('.quiz-input').value, '42');
  assert.equal(page.root.querySelector('.quiz-input').disabled, true);
  assert.equal(page.root.querySelector('.quiz-submit').hidden, true);
  assert.equal(results(page).length, 1);
});

test('保存的组件状态恢复答案，恢复过程不会重复上报作答结果', () => {
  const page = createBrowser();
  page.window.StudyRenderer.render(quiz('6×7 是多少？', 42), false, {
    state: { c0: { answers: { 0: { input: '41' } } } },
  });
  assert.equal(page.root.querySelector('.quiz-input').value, '41');
  assert.equal(page.root.querySelector('.quiz-input').disabled, true);
  assert.equal(page.root.querySelector('.quiz-question').classList.contains('is-wrong'), true);
  assert.equal(results(page).length, 0);
  page.root.querySelector('.quiz-footer').querySelector('button').click();
  assert.equal(page.root.querySelector('.quiz-input').value, '');
  assert.equal(page.root.querySelector('.quiz-input').disabled, false);
  assert.equal(page.window.StudyRenderer.getOptions().state.c0, undefined);
  submit(page, '42');
  assert.equal(results(page).length, 1);
  assert.equal(results(page)[0].correct, true);
});

test('数值格式错误不会锁定题目或发送作答结果', () => {
  const page = createBrowser();
  page.window.StudyRenderer.render(quiz('1/2 等于多少？', 0.5), false);
  submit(page, '不合法的数值');
  assert.equal(page.root.querySelector('.quiz-input').classList.contains('is-invalid'), true);
  assert.equal(page.root.querySelector('.quiz-input').disabled, false);
  assert.equal(results(page).length, 0);
  submit(page, '1/2');
  assert.equal(results(page).length, 1);
  assert.equal(results(page)[0].correct, true);
});

test('正式复习保留首次作答、问问 AI 可用且没有重做入口', () => {
  const page = createBrowser();
  page.window.StudyRenderer.render(quiz('18g 水是多少 mol？', 1), false, { canAsk: true, canRedoQuiz: false });
  submit(page, '2');
  assert.equal(results(page).length, 1);
  assert.equal(page.root.querySelector('.quiz-footer').querySelector('button'), null);
  page.root.querySelector('.quiz-ask').click();
  assert.match(page.messages.find(message => message.name === 'ask').body, /18g 水[\s\S]*我答的是 2/);
  const noAskPage = createBrowser();
  noAskPage.window.StudyRenderer.render(quiz('18g 水是多少 mol？', 1), false, { canAsk: false });
  submit(noAskPage, '2');
  assert.equal(noAskPage.root.querySelector('.quiz-ask'), null);
});

test('超出范围的模拟显示专门提示，不挂载模拟或请求自动修复', () => {
  const page = createBrowser(['renderer.js', 'components.js', 'simulation.js']);
  page.window.StudyRenderer.render('```simulation\n{"kind":"projectile","params":{"v0":60,"angle":45,"g":10}}\n```', false, { canRepair: true, canBookmark: true });
  assert.match(page.root.querySelector('.sa-component-unavailable').textContent, /60.*50.*不能按原题数据模拟/);
  assert.equal(page.root.querySelector('.simulation'), null);
  assert.equal(page.root.querySelector('.sa-repair'), null);
  assert.equal(page.root.querySelector('.sa-bookmark'), null);
  assert.equal(page.messages.filter(message => message.name === 'componentError').length, 0);
});

test('组件收藏发送规范化内容与可读标题，更新收藏态时保留作答', () => {
  const page = createBrowser();
  const markdown = quiz('$x^2$ 在 x = 2 时的值是？', 4);
  const renderer = page.window.StudyRenderer;
  renderer.render(markdown, false, { canBookmark: true });
  const button = page.root.querySelector('.sa-bookmark');
  assert.equal(button.getAttribute('aria-pressed'), 'false');
  submit(page, '4');
  const input = page.root.querySelector('.quiz-input');
  button.click();
  const event = page.messages.find(({ name }) => name === 'bookmarkComponent');
  assert.deepEqual({ ...event.body }, {
    key: 'c0', type: 'quiz', markdown: markdown.trim(), title: 'x² 在 x = 2 时的值是？',
  });

  renderer.setOptions({ bookmarked: [markdown.trim()] });
  assert.equal(button.classList.contains('is-bookmarked'), true);
  assert.equal(button.getAttribute('aria-pressed'), 'true');
  assert.ok(page.root.querySelector('.sa-bookmark') === button);
  assert.ok(page.root.querySelector('.quiz-input') === input);
  assert.equal(input.value, '4');
  assert.equal(input.disabled, true);
  renderer.setOptions({ bookmarked: [] });
  assert.equal(button.classList.contains('is-bookmarked'), false);
  assert.equal(button.getAttribute('aria-pressed'), 'false');
});

test('没有收藏入口的页面和全屏渲染器都不显示收藏按钮', () => {
  for (const options of [{ canBookmark: false }, { canBookmark: true, fullscreen: true }]) {
    const page = createBrowser();
    page.window.StudyRenderer.render(quiz('2×3 是多少？', 6), false, options);
    assert.equal(page.root.querySelector('.sa-bookmark'), null);
  }
});
