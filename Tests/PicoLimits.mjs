import assert from 'node:assert/strict'
import { contextPolicy } from '../Mac/Pico/limits.mjs'

const flash = contextPolicy({ context:262144, limit:32768 })
assert.equal(contextPolicy({}).limit.input, 61440)
assert.deepEqual(flash.limit, {context:262144, input:229376, output:32768})
assert.equal(flash.compaction.reserved,22938)
assert.equal(flash.limit.input - flash.compaction.reserved,206438)
assert.equal(contextPolicy({context:1048576,limit:32768}).compaction.reserved,101581)
const small = contextPolicy({context:65536,input:40000,limit:4096})
assert.equal(small.limit.input,40000)
assert.equal(small.compaction.reserved,4000)
assert.throws(() => contextPolicy({context:8192,limit:8192}))
console.log('PASS model context, output and compaction reserve')
