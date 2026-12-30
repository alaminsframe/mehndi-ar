"""Automated Cloudflare R2 bucket creation, .glb/design asset upload, and
Cloudflare Worker deployment using ONLY the official Cloudflare REST API
(`https://api.cloudflare.com/client/v4`) and `CLOUDFLARE_API_TOKEN`."""
import json
import mimetypes
import os
import sys
import urllib.error
import urllib.parse
import urllib.request
import uuid

API_BASE = "https://api.cloudflare.com/client/v4"
BUCKET_NAME = os.environ.get("CF_R2_BUCKET", "mehndi-ar-assets")
WORKER_NAME = os.environ.get("CF_WORKER_NAME", "mehndi-ar-api")
ROOT = "/home/antigravity/mehndi_ar"
R2_ASSETS_DIR = os.path.join(ROOT, "backend", "r2-assets")
WORKER_SCRIPT = os.path.join(ROOT, "backend", "cloudflare-worker", "src", "index.js")


def cf_request(method, path, token, data=None, content_type="application/json"):
    url = f"{API_BASE}{path}"
    headers = {"Authorization": f"Bearer {token}"}
    if content_type:
        headers["Content-Type"] = content_type
    req = urllib.request.Request(url, data=data, headers=headers, method=method)
    try:
        with urllib.request.urlopen(req, timeout=60) as resp:
            raw = resp.read()
            return resp.status, json.loads(raw.decode("utf-8")) if raw else {}
    except urllib.error.HTTPError as e:
        body = e.read().decode("utf-8", errors="replace")
        try:
            parsed = json.loads(body)
        except Exception:
            parsed = {"raw": body}
        return e.code, parsed


def main():
    token = os.environ.get("CLOUDFLARE_API_TOKEN", "").strip()
    if not token:
        print("ERROR: CLOUDFLARE_API_TOKEN is not set.", file=sys.stderr)
        sys.exit(2)

    # 1. Discover Account ID automatically
    status, res = cf_request("GET", "/accounts?per_page=10", token)
    if status != 200 or not res.get("result"):
        print(f"ERROR discovering Cloudflare account ({status}): {res}", file=sys.stderr)
        sys.exit(1)
    account = res["result"][0]
    account_id = account["id"]
    print(f"Account discovered: {account.get('name')} ({account_id})")

    # 2. Create R2 Bucket (idempotent if already exists)
    b_status, b_res = cf_request(
        "POST",
        f"/accounts/{account_id}/r2/buckets",
        token,
        data=json.dumps({"name": BUCKET_NAME}).encode("utf-8"),
    )
    if b_status in (200, 201):
        print(f"Created R2 bucket: {BUCKET_NAME}")
    elif b_status == 409 or "already exists" in json.dumps(b_res).lower():
        print(f"Using existing R2 bucket: {BUCKET_NAME}")
    else:
        print(f"ERROR creating R2 bucket ({b_status}): {b_res}", file=sys.stderr)
        sys.exit(1)

    # 3. Upload catalog.json, models/*.glb, designs/*.png into R2
    uploaded = 0
    for dirpath, _, filenames in os.walk(R2_ASSETS_DIR):
        for fname in sorted(filenames):
            full_path = os.path.join(dirpath, fname)
            rel_key = os.path.relpath(full_path, R2_ASSETS_DIR).replace("\\", "/")
            ctype = (
                "model/gltf-binary"
                if fname.endswith(".glb")
                else (mimetypes.guess_type(fname)[0] or "application/octet-stream")
            )
            with open(full_path, "rb") as f:
                blob = f.read()
            encoded_key = urllib.parse.quote(rel_key, safe="/")
            u_status, u_res = cf_request(
                "PUT",
                f"/accounts/{account_id}/r2/buckets/{BUCKET_NAME}/objects/{encoded_key}",
                token,
                data=blob,
                content_type=ctype,
            )
            if u_status not in (200, 201):
                print(f"ERROR uploading {rel_key} ({u_status}): {u_res}", file=sys.stderr)
                sys.exit(1)
            uploaded += 1
            print(f"Uploaded R2 object: {rel_key} ({len(blob)} bytes)")

    print(f"Uploaded {uploaded} objects to R2 bucket '{BUCKET_NAME}'.")

    # 4. Deploy Cloudflare Worker (ES module multipart upload with R2 bucket binding)
    with open(WORKER_SCRIPT, "rb") as f:
        worker_code = f.read()

    metadata = json.dumps(
        {
            "main_module": "index.js",
            "compatibility_date": "2025-12-01",
            "bindings": [
                {
                    "type": "r2_bucket",
                    "name": "MEHNDI_BUCKET",
                    "bucket_name": BUCKET_NAME,
                }
            ],
        }
    ).encode("utf-8")

    boundary = f"----MehndiARBoundary{uuid.uuid4().hex}"
    body = (
        f"--{boundary}\r\n"
        f'Content-Disposition: form-data; name="metadata"\r\n'
        f"Content-Type: application/json\r\n\r\n"
    ).encode("utf-8") + metadata + (
        f"\r\n--{boundary}\r\n"
        f'Content-Disposition: form-data; name="index.js"; filename="index.js"\r\n'
        f"Content-Type: application/javascript+module\r\n\r\n"
    ).encode("utf-8") + worker_code + f"\r\n--{boundary}--\r\n".encode("utf-8")

    w_status, w_res = cf_request(
        "PUT",
        f"/accounts/{account_id}/workers/scripts/{WORKER_NAME}",
        token,
        data=body,
        content_type=f"multipart/form-data; boundary={boundary}",
    )
    if w_status not in (200, 201):
        print(f"ERROR deploying Worker ({w_status}): {w_res}", file=sys.stderr)
        sys.exit(1)
    print(f"Deployed Cloudflare Worker: {WORKER_NAME}")

    # 5. Enable workers.dev subdomain route & fetch live URL
    cf_request(
        "POST",
        f"/accounts/{account_id}/workers/scripts/{WORKER_NAME}/subdomain",
        token,
        data=json.dumps({"enabled": True}).encode("utf-8"),
    )
    s_status, s_res = cf_request("GET", f"/accounts/{account_id}/workers/subdomain", token)
    subdomain = (s_res.get("result") or {}).get("subdomain")
    if subdomain:
        live_url = f"https://{WORKER_NAME}.{subdomain}.workers.dev"
        print(f"LIVE_BACKEND_URL={live_url}")
    else:
        print(f"Worker deployed; subdomain response ({s_status}): {s_res}")


if __name__ == "__main__":
    main()
