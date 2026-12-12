<?php
// Home Assistant Ingress compatibility shim for Allsky's (unmodified)
// WebUI (0.5.23, extended 0.5.25).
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
// the generated output on the way out, only when actually served
// through Ingress.
//
// 0.5.25: real hardware testing found a second, distinct case of the
// exact same underlying problem: after an action like saving Settings,
// Allsky's own redirect() helper (html/includes/functions.php) sends
// the browser's NEXT request to a root-relative URL too, via one of:
//   - a plain HTTP "Location: /index.php?..." header (non-AJAX 302, or
//     the AJAX "custom 278" variant) — the 0.5.23 fix never touched
//     HTTP headers at all, only HTML body content, so this one still
//     broke under Ingress ("404: Not Found" against Home Assistant's
//     own frontend, confirmed on real hardware after a Settings save).
//   - a JSON body {"redirect": "/index.php?...", "message": ...} (the
//     AJAX "useJsonForAjax" variant), which Allsky's own JavaScript
//     reads and navigates to itself — invisible to the HTML-only
//     rewrite below, since this response's Content-Type is
//     application/json, not text/html.
// Both are handled below, each scoped as narrowly as possible so nothing
// else in a JSON API response (execute.php and friends) is touched.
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

    // True only for a root-relative path ("/foo"), not an empty string,
    // a protocol-relative URL ("//host/foo"), or an already-absolute
    // one with a scheme.
    $is_root_relative = static function ($path) {
        return is_string($path)
            && isset($path[0]) && $path[0] === '/'
            && (!isset($path[1]) || $path[1] !== '/');
    };

    ob_start(function ($body) use ($ingress_path, $is_root_relative) {
        // Fix an absolute Location header first, regardless of this
        // response's own Content-Type: PHP hasn't actually transmitted
        // any header yet at this point — output buffer callbacks run
        // as part of flushing the FIRST real byte of output, which is
        // exactly when PHP would otherwise send queued headers for
        // real, so header_remove()/header() here still take effect.
        foreach (headers_list() as $header) {
            if (stripos($header, 'Location:') === 0) {
                $location = trim(substr($header, strlen('Location:')));
                if ($is_root_relative($location)) {
                    header_remove('Location');
                    header('Location: ' . $ingress_path . $location);
                }
                break;
            }
        }

        $content_type_html = true;
        $content_type_json = false;
        foreach (headers_list() as $header) {
            if (stripos($header, 'Content-Type:') === 0) {
                if (stripos($header, 'application/json') !== false) {
                    $content_type_json = true;
                    $content_type_html = false;
                } elseif (stripos($header, 'text/html') === false) {
                    $content_type_html = false;
                }
                break;
            }
        }

        if ($content_type_json) {
            // Allsky's own redirect() helper's AJAX "useJsonForAjax"
            // variant: {"redirect": "/url", "message": ...}, which its
            // own JavaScript reads and navigates to directly. Rewrite
            // ONLY a well-formed, root-relative "redirect" field;
            // leave every other JSON field (and any response that
            // isn't exactly this shape — e.g. execute.php's own data)
            // completely untouched.
            $decoded = json_decode($body, true);
            if (is_array($decoded)
                    && array_key_exists('redirect', $decoded)
                    && $is_root_relative($decoded['redirect'])) {
                $decoded['redirect'] = $ingress_path . $decoded['redirect'];
                return json_encode($decoded);
            }
            return $body;
        }

        if (!$content_type_html) {
            return $body;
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
            $body
        );
    });
}
