import assert from 'node:assert/strict'
import { spawn, execFileSync } from 'node:child_process'
import { once } from 'node:events'
import { readFileSync, writeFileSync } from 'node:fs'
import { createServer } from 'node:http'
import { gunzipSync } from 'node:zlib'

const [tools, key, filename] = process.argv.slice(2)
let engine
for (const signal of ['SIGINT', 'SIGTERM', 'SIGHUP']) {
    process.on(signal, () => {
        if (engine) engine.kill('SIGKILL')
        else process.exit(1)
    })
}
const requests = []
const server = createServer(async (req, res) => {
    if (req.method === 'GET') {
        assert.match(req.url, /^\/items\/\d+$/)
        res.writeHead(200, { 'Content-Length': 2 }).end('{}')
        return
    }
    assert.equal(req.method, 'POST')
    assert.equal(req.url, '/v1/batch?key=' + key)
    const chunks = []
    for await (const chunk of req) chunks.push(chunk)
    const bytes = Buffer.concat(chunks)
    assert.equal(req.headers['content-encoding'], 'gzip')
    const body = gunzipSync(bytes)
    assert.deepEqual(body, readFileSync('original.json'))
    requests.push({ method: req.method, url: req.url, headers: req.headers, body: JSON.parse(body) })
    writeFileSync('requests.json', JSON.stringify(requests))
    res.writeHead(200, { 'Content-Length': 2 }).end('{}')
})
server.listen(0, '127.0.0.1')
await once(server, 'listening')
try {
    writeFileSync('settings.ini', '[duckpanel_test]\nendpoint = http://127.0.0.1:' + server.address().port + '\n')
    execFileSync(process.env.JAVA_HOME + '/bin/java', [
        '-Duser.home=' + process.cwd(), '-jar', tools + '/bob.jar',
        '--platform', 'arm64-macos', '--settings', 'settings.ini', 'build'
    ], { stdio: 'inherit' })
    async function run(mode, version) {
        // 1.9.8 starts services before reading game.project. Deny binds only
        // in the engine so the loopback HTTP fixture remains available.
        engine = spawn('/usr/bin/sandbox-exec', [
            '-p', '(version 1)(allow default)(deny network-bind)', tools + '/dmengine_headless',
            `--config=duckpanel_test.mode=${mode}`,
            `--config=duckpanel_test.key=${key}`,
            `--config=duckpanel_test.filename=${filename}`,
            `--config=project.version=${version}`,
            'build/default/game.projectc'
        ], {
            env: { ...process.env, DM_SERVICE_PORT: 'dynamic', DM_LOG_PORT: '0' },
            stdio: 'inherit', timeout: 60000, killSignal: 'SIGKILL'
        })
        const [code, signal] = await once(engine, 'close')
        assert.throws(() => process.kill(engine.pid, 0), { code: 'ESRCH' })
        engine = undefined
        assert.equal(code, 0, 'engine exited with ' + (signal || code))
    }
    await run('save', '1.2')
    assert.equal(requests.length, 0)
    await run('recover', '2.3')
    assert.equal(requests.length, 1)
    const [{ method, url, body }] = requests
    assert.equal(method, 'POST')
    assert.equal(url, '/v1/batch?key=' + key)
    assert.equal(body.sdk.name, 'defold')
    assert.deepEqual(body.events.map(e => e.event), ['saved', 'hello'])
    assert.equal(body.events[0].props.$app_version, 'override')
    const props = body.events[1].props
    assert.equal(props.$app_version, '2.3')
    assert.equal(props.$platform, 'macos')
    assert.match(props.$locale, /^[a-z]{2,3}(-[A-Z]{2})?$/)
    assert.match(props.$screen, /^\d+x\d+$/)
    await run('blank', '')
    assert.equal(requests.length, 2)
    assert.deepEqual(requests[1].body.events.map(e => e.event), ['hello'])
    assert.ok(!('$app_version' in requests[1].body.events[0].props))
    console.log('PASS hello batch, gzip, hard-exit replay and device properties')
    await run("hooks", "1.0")
    assert.deepEqual(requests.slice(2).map(r => r.body.events.map(e => e.event)), [
        ["$error", "background"], ["background"], ["$identify", "$error", "$error"], ["quit"]
    ])
    const fatal = requests[2].body.events[0].props
    assert.equal(fatal.$fatal, true)
    assert.equal(fatal.$mechanism, "signal")
    assert.equal(fatal.$handled, false)
    assert.equal(fatal.$context.signal, 11)
    assert.deepEqual(fatal.$context.backtrace, ["0x1010", "0x3020", "0x10ab", "0x3040"])
    assert.equal(fatal.$screen_name, "Play")
    assert.deepEqual(fatal.$frames, [
        { kind: "native", addr: "0x10ab", module: 0, function: "Update" },
        { kind: "native", addr: "0x3040", module: 1, function: "Dispatch" }
    ])
    assert.deepEqual(fatal.$modules, [
        { name: "game", base: "0x1000" },
        { name: "system", base: "0x3000" }
    ])
    const reports = requests[4].body.events.slice(1).map(e => e.props)
    for (const p of reports) {
        assert.equal(p.$handled, false)
        assert.equal(p.$fatal, false)
        assert.equal(p.$mechanism, "exception")
        assert.match(p.$error_message, /script failure/)
        assert.match(p.$frames[0].file, /main.script$/)
        assert.equal(p.$frames[0].in_app, true)
        assert.ok(p.$trail.some(c => c.message === "$identify"))
    }
    assert.notEqual(reports[0].$frames[0].line, reports[1].$frames[0].line)
    await run("no_signal", "1.0")
    assert.deepEqual(requests.slice(6).map(r => r.body.events.map(e => e.event)), [["$error"]])
    const fallback = requests[6].body.events[0].props
    assert.equal(fallback.$fatal, true)
    assert.equal(fallback.$mechanism, "signal")
    assert.equal(fallback.$handled, false)
    assert.equal(fallback.$context.signal, undefined)
    assert.deepEqual(fallback.$context.backtrace, ["0x123"])
    assert.equal(fallback.$frames[0].file, "play.script")
    console.log("PASS focus, iconify, update, final, previous crash and chained script errors")

    const before = requests.length
    await run("measure", "1.0")
    const events = requests.slice(before).flatMap(r => r.body.events)
    const network = events.filter(e => e.event === "$network_stats")
    assert.equal(network.length, 1)
    const stats = network[0].props
    assert.equal(stats.$endpoint, `127.0.0.1:${server.address().port}/items/*`)
    assert.equal(stats.$method, "GET")
    assert.equal(stats.$buckets.reduce((a, b) => a + b, 0), 2)
    assert.equal(stats.$failed, 0)
    const starts = events.filter(e => e.event === "$app_start")
    assert.equal(starts.length, 1)
    assert.equal(starts[0].props.$start_kind, "cold")
    assert.ok(starts[0].props.$duration_ms >= 0 && starts[0].props.$duration_ms < 60000)
    const loads = events.filter(e => e.event === "$screen_load")
    assert.equal(loads.length, 1)
    assert.equal(loads[0].props.$screen_name, "Level 1")
    assert.ok(loads[0].props.$duration_ms >= 0)
    const hangs = events.filter(e => e.event === "$hang")
    assert.equal(hangs.length, 1)
    const duration = hangs[0].props.$duration_ms
    assert.ok(duration >= 1200 && duration < 10000)
    assert.ok(events.some(e => e.event === "$timing" && e.props.$name === "stall" && e.props.$duration_ms >= 1200))
    assert.ok(events.some(e => e.event === "$frame_stats" && e.props.$buckets.reduce((a, b) => a + b, 0) >= 5))
    console.log("PASS stall timing, hang and frame stats")
} finally {
    server.close()
}
