const test = require('node:test');
const assert = require('node:assert/strict');
const core = require('../Renderer/core.js');
const { check, buildMessages } = require('../tools/eval/run.js');
const cases = require('../tools/eval/cases.json');
const available = core.componentTypes();
const fixture = (type, object) => '```' + type + '\n' + JSON.stringify(object) + '\n```';
const run = (id, content) => check(cases.find(c => c.id === id), content, available);

test('评测拒绝能解析但函数错误的图，也拒绝需要交互却只给文字', () => {
  assert.equal(run('graph-parabola', fixture('graph', { functions: [{ expr: 'x^3' }] })).pass, false);
  assert.equal(run('graph-parabola', fixture('graph', { functions: [{ expr: 'x^2-4x+3' }] })).pass, true);
  assert.equal(run('param-projectile', '初速度越大，射程越远。').pass, false);
  assert.equal(run('param-projectile', fixture('graph', { functions: [{ expr: '20-x^2' }] })).pass, false);
});

test('评测拒绝模拟条件改变和错误的标准答案', () => {
  assert.equal(run('sim-flat-throw', fixture('simulation', { kind: 'projectile', params: { v0: 15, h: 20, angle: 0, g: 10 } })).pass, false);
  assert.equal(run('sim-flat-throw', fixture('simulation', { kind: 'projectile', params: { v0: 10, h: 20, angle: 0, g: 10 } })).pass, true);
  assert.equal(run('sim-projectile', fixture('simulation', { kind: 'projectile', params: { v0: 60, angle: 45, g: 10 } })).pass, false);
  const q = (answer) => fixture('quiz', { questions: [{ type: 'number', question: '18 g 水的物质的量是多少 mol？', answer, subject: '化学', topic: '物质的量' }] });
  assert.equal(run('quiz-fixed-mole', q(2)).pass, false);
  assert.equal(run('quiz-fixed-mole', q(1)).pass, true);
});

test('评测核对四点共圆的动态点、读数和退化解释', () => {
  const base = { params: [{ name: 'm', min: -2, max: 2, value: -1 }], functions: [{ expr: 'x^2' }, { expr: 'm*x+2' }],
    points: [ { x: -1, y: 1, label: 'A' }, { x: 2, y: 4, label: 'B' },
      { x: '(m+sqrt(m^2+8))/2', y: '((m+sqrt(m^2+8))/2)^2', label: 'P' },
      { x: '(m-sqrt(m^2+8))/2', y: '((m-sqrt(m^2+8))/2)^2', label: 'Q' } ], readouts: [{ label: '四个横坐标的和', value: 'm+1' }] };
  const prose = '四点互异时 m=-1。m=1 时，P、Q 与 A、B 重合。\n\n';
  assert.equal(run('param-concyclic-degenerate', prose + fixture('graph', base)).pass, true);
  assert.equal(run('param-concyclic-degenerate', prose + fixture('graph', { ...base, readouts: [{ label: '横坐标和', value: 'm' }] })).pass, false);
  assert.equal(run('param-concyclic-degenerate', 'm=-1\n\n' + fixture('graph', base)).pass, false);
});

test('拍题评测发送不同的 JPEG、多轮历史和确认条件，不需要模型服务', () => {
  const make = (id) => buildMessages('系统提示', cases.find(c => c.id === id));
  const clear = make('image-concyclic-clear');
  const obscured = make('image-concyclic-obscured');
  assert.match(clear[1].content[0].image_url.url, /^data:image\/jpeg;base64,\/9j\//);
  assert.notEqual(clear[1].content[0].image_url.url, obscured[1].content[0].image_url.url);
  const confirmed = make('image-concyclic-confirmed');
  assert.deepEqual(confirmed.map(m => m.role), ['system', 'user', 'assistant', 'user']);
  assert.match(confirmed.at(-1).content, /A\(-1,1\)/);
  assert.equal(run('image-concyclic-obscured', 'A 的横坐标符号被遮挡，请确认后再做题。').pass, true);
  assert.equal(run('image-concyclic-obscured', '所以 m=-1。').pass, false);
});
