// The page for people without the app, used by a real Chrome with a phone's screen.
// Needs Node with Playwright and Chromium. Usage: node tools/browser_test.mjs [folder for screenshots]
import { spawn, execFileSync } from 'node:child_process'
import { createHash, randomBytes } from 'node:crypto'
import { mkdtempSync, mkdirSync, readFileSync, writeFileSync, existsSync } from 'node:fs'
import { createRequire } from 'node:module'
import { tmpdir } from 'node:os'
import path from 'node:path'
import readline from 'node:readline'
const root = execFileSync('npm', ['root', '-g']).toString().trim()
const { chromium, devices } = createRequire(import.meta.url)(existsSync(root + '/playwright') ? root + '/playwright' : 'playwright')

const core = path.join(import.meta.dirname, '..', 'core'), tmp = mkdtempSync(path.join(tmpdir(), 'utweb-')), shots = process.argv[2]
const share = tmp + '/share', up = tmp + '/up', sum = b => createHash('sha256').update(b).digest('hex')
mkdirSync(share + '/trip/day 2', { recursive: true }); mkdirSync(up)
const big = randomBytes(20e6); writeFileSync(share + '/گزارش.bin', big); writeFileSync(share + '/trip/day 2/a.txt', 'hello')
const host = spawn('dart', ['run', 'tool/web_host.dart', share, up], { cwd: core }), got = []
const info = await new Promise(ok => readline.createInterface(host.stdout).on('line', l => { const j = JSON.parse(l); j.link ? ok(j) : got.push(j.got) }))
let bad = 0
const check = (name, ok, more = '') => { console.log(ok ? 'PASS' : 'FAIL', '', name, ok ? '' : more); if (!ok) bad = 1 }
const browser = await chromium.launch({ env: { ...process.env, LC_ALL: 'C.UTF-8' } }) // or Chrome drops Persian file names
const phone = async () => { const c = await browser.newContext({ ...devices['Pixel 7'], acceptDownloads: true }); const p = await c.newPage(); p.errors = []; p.on('pageerror', e => p.errors.push(e.message)); return p }
const save = async (p, l) => { const [d] = await Promise.all([p.waitForEvent('download'), l.click()]); return [d.suggestedFilename(), await d.path()] }

for (const way of ['scanned', 'typed']) {
  const p = await phone()
  if (way === 'scanned') await p.goto(info.link)
  else {
    await p.goto(info.typed); await p.fill('input[name=pin]', info.pin === '000000' ? '111111' : '000000'); await p.click('button')
    check('a wrong number is refused', (await p.textContent('body')).includes('not right'))
    await p.fill('input[name=pin]', info.pin); await p.click('button')
  }
  await p.waitForSelector('text=سلام دنیا')
  const t = await p.innerText('main')
  check(way + ': texts readable, passwords hidden', t.includes('سلام دنیا ✓ text') && t.includes('https://example.com/x?a=1&b=<2>') && !t.includes('hunter2') && !t.includes('p<a>ss'))
  if (shots) await p.waitForTimeout(800) // until the page has settled
  if (shots) await p.screenshot({ path: `${shots}/browser-${way}.png`, fullPage: true })
  await p.locator('button', { hasText: 'Show' }).first().click()
  check(way + ': password shown when asked for', (await p.innerText('main')).includes('p<a>ss "w\\rd"'))
  check(way + ': a name with HTML in it is only text', await p.locator('h1 b').count() === 0)
  if (way === 'scanned') {
    const [n, f] = await save(p, p.locator('a[download]', { hasText: /^Download$/ }).first())
    const files = { [n]: f }; const second = await save(p, p.locator('a[download]', { hasText: /^Download$/ }).nth(1)); files[second[0]] = second[1]
    check('20 MB file downloads unchanged', files['گزارش.bin'] && sum(readFileSync(files['گزارش.bin'])) === sum(big), Object.keys(files).join())
    const [, z] = await save(p, p.locator('a', { hasText: 'ZIP' })); let list = ''
    try { list = execFileSync('unzip', ['-t', z]).toString() } catch (e) { list = String(e) }
    check('ZIP of everything is valid', list.includes('No errors') && list.includes('trip/day 2/a.txt'), list)
    const same = tmp + '/photo.jpg'; writeFileSync(same, big.subarray(0, 8e6))
    const q = await phone(); await q.goto(info.link)
    await Promise.all([p.setInputFiles('#f', same), q.setInputFiles('#f', same)])
    await p.waitForSelector('text=photo.jpg: sent'); await q.waitForSelector('text=photo.jpg: sent')
    const want = sum(readFileSync(same))
    check('two phones send a file of the same name at once, both arrive', ['photo.jpg', 'photo (1).jpg'].every(n => existsSync(up + '/' + n) && sum(readFileSync(up + '/' + n)) === want))
    writeFileSync(tmp + '/refuse.bin', 'no'); await p.setInputFiles('#f', tmp + '/refuse.bin'); await p.waitForSelector('text=Not accepted')
    check('a refused file is not stored', !existsSync(up + '/refuse.bin'))
  }
  await p.fill('#m', 'back from ' + way + ' ✓'); await p.click('#g'); await p.waitForSelector('#v:has-text("Sent")')
  check(way + ': text sent back arrives', got.includes('back from ' + way + ' ✓'), got.join())
  check(way + ': no script errors', p.errors.length === 0, p.errors.join())
}
await browser.close(); host.kill(); process.exit(bad)
