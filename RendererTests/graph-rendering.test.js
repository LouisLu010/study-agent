const test = require('node:test');
const assert = require('node:assert/strict');
const core = require('../Renderer/core.js');
const { createBrowser } = require('./helpers/browser.js');

// 标签只是普通文本样例；不包含事件处理器或脚本，也不执行 HTML。
const label = '<点 "A"> & 数值';
const escaped = '&lt;点 &quot;A&quot;&gt; &amp; 数值';

function setup() {
  const page = createBrowser(['renderer.js']);
  const definitions = {};
  page.window.StudyComponents = {
    register: (type, definition) => { definitions[type] = definition; },
    isDark: () => false,
    lockScroll() {},
  };
  const calls = [];
  page.window.JXG = {
    COORDS_BY_USER: 0,
    Options: { text: {} },
    JSXGraph: {
      initBoard(id, options) {
        return {
          containerObj: page.document.getElementById(id),
          origin: { scrCoords: [1, 160, 120] },
          unitX: 20,
          unitY: 20,
          getBoundingBox: () => options.boundingbox,
          create(type, parents, attributes) {
            let coordinates = parents;
            const element = {
              visProp: { visible: attributes.visible !== false },
              X: () => typeof coordinates[0] === 'function' ? coordinates[0]() : coordinates[0],
              Y: () => typeof coordinates[1] === 'function' ? coordinates[1]() : coordinates[1],
              setPosition(_, next) { coordinates = next; },
              setAttribute(next) { Object.assign(this.visProp, next); },
              on() {},
            };
            calls.push({ type, parents, attributes, element });
            return element;
          },
          on() {},
          update() {},
        };
      },
      freeBoard() {},
    },
  };
  page.load('graph.js');
  page.load('geometry.js');
  return { ...page, definitions, calls };
}

function assertPlainText(attributes) {
  assert.equal(attributes.name, escaped);
  assert.equal(attributes.withLabel, true);
  assert.equal(attributes.label.parse, false);
  assert.equal(attributes.label.useMathJax, false);
  assert.equal(attributes.label.useKatex, false);
}

const context = { state: null, setState() {}, renderInline: (text) => text };

test('圆锥曲线和竖直线使用完整隐式方程绘制，图例独立控制显隐', () => {
  const page = setup();
  const parsed = core.parseGraphSpec(JSON.stringify({
    functions: [{ expr: 'x^2+y^2=4', label: '圆', domain: [-1, 1] }, { expr: 'x', label: '直线' }],
    equations: [
      { expr: 'x^2/9+y^2/4=1', label: '椭圆' },
      { expr: 'x^2/4-y^2/9=1', label: '双曲线', dashed: true },
      { expr: 'y^2=4x', label: '抛物线' },
      { expr: 'x=2', label },
    ],
  }));
  assert.equal(parsed.ok, true, parsed.error);
  page.definitions.graph.draw(page.root, parsed.value, context);
  const curves = page.calls.filter(call => call.type === 'implicitcurve');
  assert.equal(curves.length, 5);
  assert.equal(page.calls.filter(call => call.type === 'functiongraph').length, 1);
  // 只传方程，不把当前视野或误附的 domain 固定成曲线的边界。
  curves.forEach(call => assert.equal(call.parents.length, 1));
  assert.equal(curves[0].parents[0](0, 2), 0);
  assert.equal(curves[1].parents[0](-2, 0), 0);
  assert.equal(curves[2].parents[0](1, -2), 0);
  assert.equal(curves[3].parents[0](2, 9), 0);
  assert.equal(curves[4].parents[0](-2, 0), 0);
  assert.equal(curves[1].attributes.dash, 2);
  const buttons = page.root.querySelectorAll('.graph-legend-item');
  assert.deepEqual(buttons.map(button => button.textContent), ['直线', '椭圆', '双曲线', '抛物线', label, '圆']);
  buttons[2].click();
  assert.equal(curves[1].element.visProp.visible, false);
  assert.equal(buttons[2].getAttribute('aria-pressed'), 'false');
  assert.equal(curves[0].element.visProp.visible, true);
  buttons[2].click();
  assert.equal(curves[1].element.visProp.visible, true);
});

test('方程曲线恢复参数后可拖动、保存和复位', () => {
  const page = setup();
  const parsed = core.parseGraphSpec(JSON.stringify({
    xRange: [-5, 5], yRange: [-5, 5],
    params: [{ name: 'a', min: 1, max: 4, value: 2 }],
    equations: [{ expr: 'x^2+y^2=a^2' }],
    points: [{ x: 'a', y: 0, label: '右顶点' }],
    readouts: [{ label: '半径', value: 'a' }],
    formula: 'x^2+y^2={a}^2',
  }));
  assert.equal(parsed.ok, true, parsed.error);
  const states = [];
  page.definitions.graph.draw(page.root, parsed.value, { ...context, state: { a: 3 }, setState: state => states.push(state) });
  const equation = page.calls.find(call => call.type === 'implicitcurve').parents[0];
  const point = page.calls.find(call => call.type === 'point' && call.attributes.withLabel).element;
  const slider = page.root.querySelector('input');
  assert.equal(equation(0, 3), 0);
  assert.equal(point.X(), 3);
  assert.equal(slider.value, '3');
  slider.value = '4';
  slider.dispatchEvent({ type: 'input' });
  assert.equal(equation(0, -4), 0);
  assert.equal(point.X(), 4);
  assert.equal(page.root.querySelector('.graph-readout-value').textContent, '4');
  assert.equal(page.root.querySelector('.graph-formula').textContent, 'x^2+y^2=4^2');
  slider.dispatchEvent({ type: 'change' });
  assert.equal(states[0].a, 4);
  page.root.querySelector('.graph-reset').click();
  assert.equal(equation(-2, 0), 0);
  assert.equal(point.X(), 2);
  assert.equal(states[1], null);
  assert.equal(slider.value, '2');
});

test('坐标图实际绘制点和线段时将 JSXGraph 标签转为纯文本', () => {
  const page = setup();
  const parsed = core.parseGraphSpec(JSON.stringify({
    xRange: [-2, 4], yRange: [-2, 4],
    points: [{ x: 1, y: 1, label }],
    segments: [{ from: [0, 0], to: [1, 1], label }],
  }));
  assert.equal(parsed.ok, true, parsed.error);
  page.definitions.graph.draw(page.root, parsed.value, context);
  const labeled = page.calls.filter((call) => call.attributes.withLabel);
  assert.deepEqual(labeled.map((call) => call.type).sort(), ['point', 'segment']);
  labeled.forEach((call) => assertPlainText(call.attributes));
  assert.deepEqual(Array.from(labeled.find((call) => call.type === 'point').attributes.label.offset), [6, 8]);
});

test('几何图实际绘制的各类模型标签均使用纯文本配置', () => {
  const page = setup();
  const parsed = core.parseGeometrySpec(JSON.stringify({
    elements: [
      { type: 'point', id: 'A', x: 0, y: 0, label },
      { type: 'point', id: 'B', x: 4, y: 0, label },
      { type: 'point', id: 'C', x: 0, y: 3, label },
      { type: 'segment', id: 's', through: ['A', 'B'], label },
      { type: 'line', id: 'l', through: ['A', 'C'], label },
      { type: 'ray', id: 'r', through: ['B', 'C'], label },
      { type: 'circle', id: 'c', center: 'A', through: 'B', label },
      { type: 'polygon', id: 'p', vertices: ['A', 'B', 'C'], label },
      { type: 'angle', id: 'a', points: ['B', 'A', 'C'], label },
      { type: 'midpoint', id: 'M', of: ['B', 'C'], label },
      { type: 'intersection', id: 'X', of: ['l', 'r'], label },
      { type: 'foot', id: 'H', from: 'C', to: 's', label },
      { type: 'point', id: 'G', x: 2, y: 0, on: 's', label },
    ],
  }));
  assert.equal(parsed.ok, true, parsed.error);
  page.definitions.geometry.draw(page.root, parsed.value, context);
  const labeled = page.calls.filter((call) => call.attributes.withLabel);
  assert.equal(labeled.length, parsed.value.elements.length);
  labeled.forEach((call) => assertPlainText(call.attributes));
  const angle = labeled.find((call) => call.type === 'nonreflexangle');
  assert.equal(angle.attributes.label.strokeColor, '#ff9500');
  const point = labeled.find((call) => call.type === 'point');
  assert.deepEqual(Array.from(point.attributes.label.offset), [9, 11]);
});

test('未填写和隐藏的图形标签保持原有显示规则', () => {
  const page = setup();
  const parsed = core.parseGeometrySpec(JSON.stringify({ elements: [
    { type: 'point', id: 'A', x: 0, y: 0 },
    { type: 'point', id: 'B', x: 1, y: 0, hidden: true, label },
    { type: 'segment', id: 's', through: ['A', 'B'] },
  ] }));
  assert.equal(parsed.ok, true, parsed.error);
  page.definitions.geometry.draw(page.root, parsed.value, context);
  const [point, hidden, segment] = page.calls;
  assert.equal(point.attributes.name, 'A');
  assert.equal(point.attributes.withLabel, true);
  assert.equal(hidden.attributes.withLabel, false);
  assert.equal(hidden.attributes.visible, false);
  assert.equal(segment.attributes.name, '');
  assert.equal(segment.attributes.withLabel, false);
});

test('图中的滑块、重合提示和解释按钮使用同一份实时状态', () => {
  const page = setup();
  const parsed = core.parseGraphSpec(JSON.stringify({
    params: [{ name: 'm', min: -2, max: 2, value: -1 }],
    functions: [{ expr: 'x^2' }, { expr: 'm*x+2' }],
    points: [{ x: -1, y: 1, label: 'A' }, { x: 2, y: 4, label: 'B' },
      { x: '(m+sqrt(m^2+8))/2', y: '((m+sqrt(m^2+8))/2)^2', label: 'P' },
      { x: '(m-sqrt(m^2+8))/2', y: '((m-sqrt(m^2+8))/2)^2', label: 'Q' }],
    readouts: [{ label: '横坐标和', value: 'm+1' }],
  }));
  assert.equal(parsed.ok, true, parsed.error);
  const asks = [], states = [];
  page.definitions.graph.draw(page.root, parsed.value, { ...context, canAsk: true, ask: text => asks.push(text), setState: state => states.push(state) });
  const notice = page.root.querySelector('.graph-overlap-notice');
  assert.equal(notice.hidden, true);
  const slider = page.root.querySelector('input');
  slider.value = '1';
  slider.dispatchEvent({ type: 'input' });
  slider.dispatchEvent({ type: 'change' });
  assert.equal(notice.hidden, false);
  assert.match(notice.textContent, /只有 2 个不同点/);
  assert.equal(page.root.querySelector('.graph-readout-value').textContent, '2');
  assert.equal(states.at(-1).m, 1);
  page.root.querySelector('.graph-ask').click();
  assert.match(asks[0], /当前参数：m=1[\s\S]*只有 2 个不同点/);
  page.root.querySelector('.graph-reset').click();
  assert.equal(notice.hidden, true);
  assert.equal(states.at(-1), null);
});
