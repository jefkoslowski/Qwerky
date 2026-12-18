const API_HOST = "us.i.posthog.com"
const ASSET_HOST = "us-assets.i.posthog.com"

async function handleRequest(request, ctx) {
  const url = new URL(request.url)
  const pathname = url.pathname
  const search = url.search
  const pathWithParams = pathname + search

  if (pathname.startsWith("/static/") || pathname.startsWith("/array/")) {
    return retrieveAsset(request, pathWithParams, ctx)
  } else {
    return forwardRequest(request, pathWithParams)
  }
}

async function retrieveAsset(request, pathname, ctx) {
  let response = await caches.default.match(request)
  if (!response) {
    response = await fetch(`https://${ASSET_HOST}${pathname}`)
    ctx.waitUntil(caches.default.put(request, response.clone()))
  }
  return allowOrigin(request, response)
}

// The asset fetch sends no Origin, and the cache keys on the URL alone, so the stored
// /array/<token>/config has no Access-Control-Allow-Origin and the browser rejects it.
// Answer each page's Origin after the cache, as PostHog's asset host does.
function allowOrigin(request, response) {
  const origin = request.headers.get("Origin")
  if (!origin || response.headers.has("Access-Control-Allow-Origin")) {
    return response
  }
  const headers = new Headers(response.headers)
  headers.set("Access-Control-Allow-Origin", origin)
  if (!/\borigin\b/i.test(headers.get("Vary") ?? "")) {
    headers.append("Vary", "Origin")
  }
  return new Response(response.body, { status: response.status, statusText: response.statusText, headers })
}

async function forwardRequest(request, pathWithSearch) {
  const ip = request.headers.get("CF-Connecting-IP") || ""
  const originHeaders = new Headers(request.headers)
  originHeaders.delete("cookie")
  // Forward PostHog keys (Bearer phc_, phs_ or phx_), which the SDKs need. Strip any other credentials.
  // To allow an older key without one of these prefixes, also match its exact 'Bearer <key>' value.
  if (!/^Bearer ph[csx]_/.test(originHeaders.get("authorization") ?? "")) {
    originHeaders.delete("authorization")
  }
  originHeaders.set("X-Forwarded-For", ip)

  const originRequest = new Request(`https://${API_HOST}${pathWithSearch}`, {
    method: request.method,
    headers: originHeaders,
    body: request.method !== "GET" && request.method !== "HEAD" ? await request.arrayBuffer() : null,
    redirect: request.redirect
  })

  return await fetch(originRequest)
}

export default {
  async fetch(request, env, ctx) {
    return handleRequest(request, ctx);
  }
};
