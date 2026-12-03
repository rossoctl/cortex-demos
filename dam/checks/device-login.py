"""Approve a Keycloak device login as a user, without a browser (local DAM installs only).

usage: python3 -I kc.py <verification URL with user_code> <user> <password>

The local install serves Keycloak on plain HTTP but sets Secure cookies, which curl and
http.cookiejar refuse to keep, so this keeps the cookies itself and follows redirects.
"""
import html, http.client, re, sys, urllib.parse

url, user, password = sys.argv[1:4]
cookies = {}


def fetch(target, data=None, hops=10):
    for _ in range(hops):
        u = urllib.parse.urlsplit(target)
        conn = http.client.HTTPConnection(u.hostname, u.port or 80, timeout=15)
        headers = {"Cookie": "; ".join(f"{k}={v}" for k, v in cookies.items())}
        body = None
        if data is not None:
            body = urllib.parse.urlencode(data)
            headers["Content-Type"] = "application/x-www-form-urlencoded"
        conn.request("POST" if body else "GET", u.path + ("?" + u.query if u.query else ""), body, headers)
        r = conn.getresponse()
        for k, v in r.getheaders():
            if k.lower() == "set-cookie":
                name, _, rest = v.partition("=")
                cookies[name.strip()] = rest.split(";", 1)[0]
        page = r.read().decode(errors="replace")
        if r.status in (301, 302, 303, 307) and r.getheader("Location"):
            target = urllib.parse.urljoin(target, r.getheader("Location"))
            data = None
            continue
        return target, page
    raise SystemExit("too many redirects")


def kc(page, key):
    m = re.search(r'"%s": *"([^"]*)"' % key, page)
    return m and html.unescape(m.group(1).replace("\\/", "/"))


where, page = fetch(url)
for _ in range(4):
    page_id = kc(page, "pageId")
    print("page:", page_id)
    if page_id in ("login", "login.ftl"):
        action = kc(page, "loginAction")
        where, page = fetch(urllib.parse.urljoin(where, action), {"username": user, "password": password})
    elif page_id and "grant" in page_id:
        action = kc(page, "oauthAction") or kc(page, "loginAction")
        code = re.search(r'"code": *"([^"]*)"', page)
        where, page = fetch(urllib.parse.urljoin(where, action), {"accept": "Yes", "code": code.group(1) if code else ""})
    else:
        break
m = re.search(r'"summary": *"([^"]*)"', page)
print("message:", m and m.group(1))
