<?php
// Home Assistant Ingress compatibility shim for Allsky's (unmodified)
// WebUI (0.5.23).
//
// Confirmed against Home Assistant's own developer docs
// (contributors.home-assistant.io/apps/guides/ingress/): Supervisor
// serves this add-on's WebUI, when opened from the HA sidebar, under a
// per-installation sub-path (e.g. "/api/hassio_ingress/<token>/"), and
// explicitly warns that an app generating absolute, root-relative links
// ("/css/allsky.css") will have them "point to Home Assistant instead
// of your app and fail" — exactly the real-hardware symptom this fixes
// (page loads under Ingress, but with zero CSS/JS, both 404ing against
// Home Assistant's own frontend instead of this add-on). The documented
// fix is for the app to use relative URLs throughout, but Allsky's own
// templates hardcode root-relative ones, and this project deliberately
// never modifies Allsky's own source — so instead, this prepends to
// every PHP request (via php.ini's auto_prepend_file; see
// rootfs/etc/php/8.2/fpm/conf.d/zz-allsky-ha-ingress.ini) and rewrites
// the generated HTML on the way out, only when actually served through
// Ingress.
//
// Supervisor sets this path on the request as a header: the current,
// documented one is X-Forwarded-Prefix (Home Assistant 2026.12+); the
// older X-Ingress-Path carries the same value and still works on
// earlier HA Core releases (deprecated, removed in HA 2027.12). Try
// both, preferring the current one, per Home Assistant's own guidance.
// Direct, non-Ingress access (the add-on's own port, or the "Open Web
// UI" button) sends neither header, so this is a no-op there — the
// page is served completely unmodified in that case.
$ingress_path = $_SERVER['HTTP_X_FORWARDED_PREFIX'] ?? $_SERVER['HTTP_X_INGRESS_PATH'] ?? '';

if ($ingress_path !== '') {
    // Strip any trailing slash so "$ingress_path/css/x.css" doesn't end
    // up with a doubled one.
    $ingress_path = rtrim($ingress_path, '/');

    ob_start(function ($html) use ($ingress_path) {
        // Only rewrite actual HTML responses — this prepend file runs
        // ahead of EVERY PHP request in this pool, including JSON API
        // endpoints (e.g. execute.php), whose response bodies must
        // reach the WebUI's own JavaScript completely unmodified.
        foreach (headers_list() as $header) {
            if (stripos($header, 'Content-Type:') === 0
                    && stripos($header, 'text/html') === false) {
                return $html;
            }
        }

        // href="/..., src="/..., action="/... -> prefixed with the
        // Ingress path. Matches both double- and single-quoted
        // attributes: index.php emits some action links single-quoted
        // (href='/execute.php?...'), which a double-quote-only pattern
        // would miss, leaving those specific links rooted at Home
        // Assistant instead of the add-on (Codex review finding on
        // PR #23). The negative lookahead excludes a second leading
        // slash, so a protocol-relative URL (href="//example.com/...")
        // is left alone, for either quote style.
        return preg_replace(
            '/\b(href|src|action)=(["\'])\/(?!\/)/',
            '$1=$2' . $ingress_path . '/',
            $html
        );
    });
}
