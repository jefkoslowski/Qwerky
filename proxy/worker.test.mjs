// Run with `node --test proxy/`.
// Guards the fix for browsers rejecting the remote config the Worker served without
// Access-Control-Allow-Origin, on a cache miss and from the cache.
import assert from "node:assert/strict"
import { beforeEach, test } from "node:test"
import worker from "./worker.js"

const SITE = "https://jefkoslowski.github.io"
const CONFIG = "https://qk-relay.jef-koslowski.workers.dev/array/phc_rqQX4Q4gJPWJh9SCLg6Syp3UwKDhp5WksHuYLLtvcdCb/config"

// What us-assets.i.posthog.com answers for the config when the request carries no Origin.
const upstreamBody = '{"analytics":{"endpoint":"/i/v0/e/"},"captureDeadClicks":true,"capturePerformance":{"network_timing":true,"web_vitals":true}}'
const upstreamHeaders = {
  "content-type": "application/json",
  "cache-control": "public, max-age=300",
  "vary": "Origin, Referer,origin, access-control-request-method, access-control-request-headers, Accept-Encoding",
  "access-control-allow-credentials": "true",
}

let upstreamCalls
let pending

beforeEach(() => {
  upstreamCalls = 0
  pending = []
  // Cloudflare's Cache API keys on the URL alone; a Map by URL behaves the same way.
  const stored = new Map()
  globalThis.caches = {
    default: {
      match: async (request) => stored.get(request.url)?.clone(),
      put: async (request, response) => { stored.set(request.url, response) },
    },
  }
  globalThis.fetch = async () => {
    upstreamCalls++
    return new Response(upstreamBody, { headers: upstreamHeaders })
  }
})

async function get(url, headers = {}) {
  const ctx = { waitUntil: (promise) => pending.push(promise) }
  const response = await worker.fetch(new Request(url, { headers }), {}, ctx)
  await Promise.all(pending)
  return response
}

test("a page's config request on a cache miss is allowed for that page's origin", async () => {
  const response = await get(CONFIG, { Origin: SITE })

  assert.equal(upstreamCalls, 1)
  assert.equal(response.status, 200)
  assert.equal(response.headers.get("access-control-allow-origin"), SITE)
  assert.equal(response.headers.get("access-control-allow-credentials"), "true")
  assert.equal(await response.text(), upstreamBody)
})

test("a cached config stored without an Origin is still allowed for the page", async () => {
  await get(CONFIG)
  const response = await get(CONFIG, { Origin: SITE })

  assert.equal(upstreamCalls, 1)
  assert.equal(response.headers.get("access-control-allow-origin"), SITE)
  assert.equal(await response.text(), upstreamBody)
})
