#!/usr/bin/env python3
"""Log in to a platform UI through Keycloak the way a browser does, then fetch
more URLs with the same session. Used by CI to prove single sign-on works end
to end; handy for checking it by hand too.

    SSO_PASSWORD=... scripts/sso-login.py LOGIN_URL USER [URL ...]

LOGIN_URL is a page that sends you to Keycloak (a protected UI, Grafana's
/login/generic_oauth, ArgoCD's /auth/login). The script follows the redirects,
submits Keycloak's login form, follows the redirects back, then GETs every
further URL with the same cookies. It prints one JSON object per URL:
{"url", "status", "final_url", "body"}.

Why not curl: Keycloak marks its cookies Secure. Browsers treat
http://*.localhost as a secure context and send them; curl and Python only
send Secure cookies over HTTPS. The cookie policy below does what a browser
does for *.localhost and nothing more.
"""
import html
import http.cookiejar
import json
import os
import re
import sys
import urllib.error
import urllib.parse
import urllib.request


class LocalhostIsSecure(http.cookiejar.DefaultCookiePolicy):
    def return_ok_secure(self, cookie, request):
        host = urllib.parse.urlsplit(request.get_full_url()).hostname or ""
        if host == "localhost" or host.endswith(".localhost"):
            return True
        return super().return_ok_secure(cookie, request)


def main():
    if len(sys.argv) < 3:
        sys.exit(__doc__)
    login_url, user, *more = sys.argv[1:]
    password = os.environ["SSO_PASSWORD"]

    jar = http.cookiejar.CookieJar(policy=LocalhostIsSecure())
    opener = urllib.request.build_opener(urllib.request.HTTPCookieProcessor(jar))

    def fetch(url, data=None):
        try:
            resp = opener.open(url, data=data, timeout=30)
            return resp.status, resp.geturl(), resp.read().decode("utf-8", "replace")
        except urllib.error.HTTPError as e:
            return e.code, e.geturl(), e.read().decode("utf-8", "replace")

    def report(url, status, final_url, body):
        print(json.dumps({"url": url, "status": status, "final_url": final_url, "body": body}))

    # 1. The UI sends us to Keycloak's login form.
    status, final_url, body = fetch(login_url)
    match = re.search(r'action="([^"]*login-actions/authenticate[^"]*)"', body)
    if not match:
        report(login_url, status, final_url, body)
        sys.exit(f"No Keycloak login form after {login_url} (ended on {final_url}, HTTP {status})")

    # 2. Submit it; the redirects lead back to the UI, which sets its session.
    form = urllib.parse.urlencode({"username": user, "password": password}).encode()
    status, final_url, body = fetch(html.unescape(match.group(1)), data=form)
    report(login_url, status, final_url, body)

    # 3. Anything else, with the same session (Keycloak's SSO cookie included).
    for url in more:
        report(url, *fetch(url))


if __name__ == "__main__":
    main()
