// node server/test.mjs: thử máy chủ với mô hình giả.
import assert from 'node:assert/strict';
import app from './src/index.js';

const calls = [];
function env({ words = '{"ok":true,"en":"a red shirt"}', boom } = {}) {
  return {
    AI: {
      run: async (model, input) => {
        if (boom) throw new Error(boom);
        if (input.messages) return { choices: [{ message: { content: words } }] };
        const f = await new Response(input.multipart.body, { headers: { 'content-type': input.multipart.contentType } }).formData();
        calls.push(Object.fromEntries(f));
        return { image: 'QUJD' };
      },
    },
  };
}
const post = (path, body, e) => {
  const s = JSON.stringify(body);
  return app.fetch(new Request(`https://x${path}`, { method: 'POST', body: s, headers: { 'content-length': `${s.length}` } }), e);
};
const size = { width: 992, height: 992 };

let r = await post('/edit', { image: 'QQ==', mark: 'Qg==', prompt: 'áo đỏ', seed: 5, ...size }, env());
assert.equal(r.status, 200);
assert.equal((await r.json()).image, 'QUJD');
assert.match(calls.at(-1).prompt, /a red shirt/);
assert.equal(calls.at(-1).seed, '5');
assert.equal(await calls.at(-1).input_image_1.text(), 'B');

r = await post('/erase', { image: 'QQ==', mark: 'Qg==', ...size }, env());
assert.equal(r.status, 200);
assert.match(calls.at(-1).prompt, /Remove everything/);
r = await post('/create', { prompt: 'cá voi', width: 1024, height: 1024 }, env());
assert.equal(r.status, 404, 'đã bỏ phần tạo ảnh');

const code = async (p) => (await (await p).json()).error;
assert.equal(await code(post('/edit', { image: 'QQ==', mark: 'Qg==', prompt: 'x', ...size }, env({ words: '{"ok":false}' }))), 'refused');
assert.equal(await code(post('/edit', { image: 'QQ==', mark: 'Qg==', prompt: 'x', ...size }, env({ words: 'hmm' }))), 'busy');
assert.equal(await code(post('/edit', { image: 'QQ==', mark: 'Qg==', prompt: 'x', ...size }, env({ boom: '4006: you have used up your daily free allocation of 10,000 neurons' }))), 'empty');
assert.equal(await code(post('/edit', { image: 'QQ==', mark: 'Qg==', prompt: '  ', ...size }, env())), 'bad');
assert.equal(await code(post('/edit', { image: 'QQ==', mark: 'Qg==', prompt: 'x', width: 9000, height: 512 }, env())), 'bad');
assert.equal(await code(post('/edit', { prompt: 'x', ...size }, env())), 'bad');
console.log('máy chủ: đạt');
