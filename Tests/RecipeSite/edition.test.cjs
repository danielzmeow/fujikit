'use strict';
const assert = require('node:assert/strict');
const { test } = require('node:test');
const fs = require('node:fs');
const path = require('node:path');
const { createHash } = require('node:crypto');
const base = path.resolve(process.env.FUJIKIT_SITE_DIR || path.join(__dirname, '../../site'));
const read = p => fs.readFileSync(path.join(base, p));
const text = p => read(p).toString();
const media = require('./demo-manifest.json');
const gallery = require('./looks-manifest.json');
const catalog = require('../../PreviewKit/Sources/FujiPreviewKit/Resources/tables.json');
const digest = bytes => createHash('sha256').update(bytes).digest('hex');

test('demo links match the separate Pages assets and credited originals', () => {
  const expected = ['demo/edit.json', 'demo/Magazine.pdf'];
  for (const layout of ['Carousel', 'Stories']) {
    for (let i = 1; i <= 5; i++) expected.push('demo/' + layout + '/0' + i + '.jpg');
  }
  for (let i = 1; i <= 4; i++) expected.push('demo/spreads/print-' + i + '.jpg');
  const html = text('darkroom.html');
  assert.match(html, /href="demo\/photographs\/CREDITS\.txt"/);
  const originals = [...html.matchAll(/href="demo\/photographs\/(iss\d+e\d+\.jpg)"/g)].map(m => m[1]);
  assert.equal(originals.length, 8);
  // Pin the reviewed Darkroom 0.7.1 sample independently of the Pages manifest.
  // In its Sample directory run LC_ALL=C shasum -a 256 CREDITS.txt SHA256SUMS iss*.jpg | shasum -a 256
  const lines = ['CREDITS.txt', 'SHA256SUMS', ...originals].sort().map(file => {
    const name = 'demo/photographs/' + file;
    expected.push(name);
    assert.match(media[name], /^[a-f0-9]{64}$/, name);
    return media[name] + '  ' + file + '\n';
  });
  assert.deepEqual(expected.sort(), Object.keys(media).sort());
  assert.equal(digest(lines.join('')), 'e4453075602038496d3d340423aa143a9170ab4b721fb5b771fe61758fecb8f4');
});

// The source checkout omits the gallery. An explicitly staged site must include it.
if (process.env.FUJIKIT_SITE_DIR || fs.existsSync(path.join(base, 'demo'))) test('the staged gallery matches all published hashes', () => {
  for (const [name, hash] of Object.entries(media)) assert.equal(digest(read(name)), hash, name);
  const hashes = new Map();
  for (const line of text('demo/photographs/SHA256SUMS').trim().split('\n')) {
    const [hash, file] = line.split('  ');
    assert.match(file, /^iss\d+e\d+\.jpg$/);
    assert.equal(media['demo/photographs/' + file], hash, file);
    hashes.set(file, hash);
  }
  assert.equal(hashes.size, 8);
  assert.deepEqual(fs.readdirSync(path.join(base, 'demo/photographs')).sort(), [...hashes.keys(), 'CREDITS.txt', 'SHA256SUMS'].sort());
  const credits = text('demo/photographs/CREDITS.txt');
  const credited = [...credits.matchAll(/^https:\/\/images\.nasa\.gov\/details\/(iss\d+e\d+)$/gm)].map(m => m[1] + '.jpg');
  assert.deepEqual(credited.sort(), [...hashes.keys()].sort());
  const edit = JSON.parse(text('demo/edit.json'));
  assert.equal(edit.personalized, false);
  assert.equal(edit.route, 'local');
  assert.equal(edit.picks.length, 5);
  for (const pick of edit.picks) {
    assert.ok(hashes.has(pick.source));
    assert.equal(pick.sha256, hashes.get(pick.source));
    for (const layout of ['Carousel', 'Stories']) {
      assert.equal(read('demo/' + layout + '/' + pick.file).readUInt16BE(), 0xffd8);
    }
  }
  for (let i = 1; i <= 4; ++i) {
    assert.equal(read('demo/spreads/print-' + i + '.jpg').readUInt16BE(), 0xffd8);
  }
  assert.equal(read('demo/Magazine.pdf').subarray(0, 5).toString(), '%PDF-');
});

test('the Pages comparison includes the camera reference and every measured look', () => {
  const pictures = ['camera.jpg', ...catalog.looks.map(look => look.id + '.jpg')];
  const expected = [...pictures, 'index.html', 'NOTICE.txt'].sort();
  assert.match(text('index.html'), /href="looks\/"/);
  assert.deepEqual(Object.keys(gallery).sort(), expected.map(file => 'looks/' + file));
  for (const hash of Object.values(gallery)) assert.match(hash, /^[a-f0-9]{64}$/);
  const notice = path.join(__dirname, '../../PreviewKit/Sources/FujiPreviewKit/Resources/NOTICE.txt');
  assert.equal(gallery['looks/NOTICE.txt'], digest(fs.readFileSync(notice)));

  // Generated photos stay on gh-pages. A staged copy must match the entire reviewed set.
  const directory = path.join(base, 'looks');
  if (!fs.existsSync(directory)) return;
  assert.deepEqual(fs.readdirSync(directory).sort(), expected);
  for (const [file, hash] of Object.entries(gallery)) assert.equal(digest(read(file)), hash, file);
  const choices = [...text('looks/index.html').matchAll(/<button data-src="([^"]+)"/g)];
  assert.deepEqual(choices.map(match => match[1]).sort(), pictures.sort());
  for (const file of pictures) assert.equal(read('looks/' + file).readUInt16BE(), 0xffd8);
});

test('the project site stays usable on a repository subpath and loads only local assets', () => {
  for (const name of ['index.html', 'darkroom.html', 'recipes/index.html']) {
    const html = text(name);
    assert.match(html, /connect-src 'none'/);
    for (const [, kind, link] of html.matchAll(/\b(href|src)="([^"]+)"/g)) {
      if (link.startsWith('#')) {
        assert.ok(html.includes('id="' + link.slice(1) + '"'));
      } else if (link.startsWith('https://')) {
        assert.equal(kind, 'href');
      } else {
        if (link === 'looks/' && name === 'index.html') {
          assert.equal(kind, 'href');
          assert.ok(Object.hasOwn(gallery, link + 'index.html'));
          continue;
        }
        if (link.startsWith('demo/')) {
          assert.ok(Object.hasOwn(media, link));
          continue;
        }
        const asset = path.resolve(base, path.dirname(name), link);
        assert.ok(asset === base || asset.startsWith(base + path.sep));
        assert.ok(fs.statSync(asset).isFile() || fs.statSync(path.join(asset, 'index.html')).isFile());
      }
    }
  }
});

test('the toolkit links every verified USB record and only those records', () => {
  const directory = path.resolve(__dirname, '../../records/verified');
  const entries = fs.readdirSync(directory).filter(file => file.endsWith('.json')).sort();
  const links = [...text('index.html').matchAll(/href="https:\/\/github\.com\/maam00\/fujikit\/blob\/main\/records\/verified\/([^"]+)">([^<]+)</g)];
  assert.deepEqual(links.map(link => decodeURIComponent(link[1])).sort(), entries);
  for (const [, file, version] of links) {
    const record = JSON.parse(fs.readFileSync(path.join(directory, decodeURIComponent(file)), 'utf8'));
    assert.equal(record.result, 'qualified');
    assert.equal(record.firmware, version);
    for (const check of ['write', 'readback', 'exact_restore', 'restart_persistence']) {
      assert.equal(record.checks[check].result, 'passed');
    }
  }
});
