/**
 * Content-Security-Policy with a per-request nonce (Next.js adds it to its own scripts).
 * `form-action` must include Keycloak: the sign-in form POST is redirected to its login page,
 * and browsers apply form-action to redirects.
 */
export function buildCsp(nonce: string, opts: { keycloakOrigin: string; dev: boolean }): string {
  const directives: Record<string, string[]> = {
    "default-src": ["'self'"],
    "script-src": ["'self'", `'nonce-${nonce}'`, "'strict-dynamic'", ...(opts.dev ? ["'unsafe-eval'"] : [])],
    // Next.js and next/font inject <style> elements; inline styles are low risk compared to scripts.
    "style-src": ["'self'", "'unsafe-inline'"],
    "img-src": ["'self'", "data:"],
    "font-src": ["'self'"],
    "connect-src": ["'self'", ...(opts.dev ? ["ws:"] : [])],
    // Explicit even when equal to default-src: ZAP 10055 flags directives left to fallback.
    "worker-src": ["'self'"],
    "manifest-src": ["'self'"],
    "media-src": ["'self'"],
    "frame-src": ["'none'"],
    "form-action": ["'self'", opts.keycloakOrigin],
    "frame-ancestors": ["'none'"],
    "base-uri": ["'self'"],
    "object-src": ["'none'"],
  };
  return Object.entries(directives)
    .map(([name, values]) => `${name} ${values.join(" ")}`)
    .join("; ");
}

/** Static headers, applied to every response by next.config.ts. */
export const STATIC_SECURITY_HEADERS = [
  { key: "Strict-Transport-Security", value: "max-age=63072000; includeSubDomains; preload" },
  { key: "X-Content-Type-Options", value: "nosniff" },
  { key: "Referrer-Policy", value: "strict-origin-when-cross-origin" },
  { key: "X-Frame-Options", value: "DENY" },
  { key: "Permissions-Policy", value: "camera=(), microphone=(), geolocation=(), payment=()" },
  { key: "Cross-Origin-Opener-Policy", value: "same-origin" },
  { key: "Cross-Origin-Resource-Policy", value: "same-origin" },
  // Every sub-resource is same-origin (self-hosted fonts, no third party): cross-origin isolation is free.
  { key: "Cross-Origin-Embedder-Policy", value: "require-corp" },
];
