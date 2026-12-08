"""Local Sparkle 2 appcast and throttled archive server for macOS CI update tests (issue #2366).

Usage: python3 sparkle-test-server.py PORT ARCHIVE_PATH SHORT_VERSION BUILD_VERSION ED_SIGNATURE
"""

import os
import sys
import time
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

PORT = int(sys.argv[1])
ARCHIVE_PATH = sys.argv[2]
SHORT_VERSION = sys.argv[3]
BUILD_VERSION = sys.argv[4]
ED_SIGNATURE = sys.argv[5]
ARCHIVE_NAME = os.path.basename(ARCHIVE_PATH)
ARCHIVE_SIZE = os.path.getsize(ARCHIVE_PATH)


def appcast_xml() -> bytes:
    url = f"http://127.0.0.1:{PORT}/{ARCHIVE_NAME}"
    return f"""<?xml version="1.0" encoding="utf-8"?>
<rss version="2.0" xmlns:sparkle="http://www.andymatuschak.org/xml-namespaces/sparkle">
  <channel>
    <title>Hypomnema Updates</title>
    <item>
      <title>Version {SHORT_VERSION}</title>
      <sparkle:version>{BUILD_VERSION}</sparkle:version>
      <sparkle:shortVersionString>{SHORT_VERSION}</sparkle:shortVersionString>
      <description><![CDATA[<p>Hypomnema {SHORT_VERSION} test update.</p>]]></description>
      <enclosure
        url="{url}"
        length="{ARCHIVE_SIZE}"
        type="application/octet-stream"
        sparkle:edSignature="{ED_SIGNATURE}" />
    </item>
  </channel>
</rss>
""".encode("utf-8")


class Handler(BaseHTTPRequestHandler):
    def do_GET(self):
        if self.path == "/appcast.xml":
            body = appcast_xml()
            self.send_response(200)
            self.send_header("Content-Type", "application/xml; charset=utf-8")
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)
            return
        if self.path == f"/{ARCHIVE_NAME}":
            self.send_response(200)
            self.send_header("Content-Type", "application/zip")
            self.send_header("Content-Length", str(ARCHIVE_SIZE))
            self.end_headers()
            # Stream across ~12 chunks over ~3 seconds so the UI test reliably captures Sparkle's
            # downloading progress bar before the transfer finishes.
            chunk_size = max(1, (ARCHIVE_SIZE + 11) // 12)
            with open(ARCHIVE_PATH, "rb") as fh:
                while True:
                    chunk = fh.read(chunk_size)
                    if not chunk:
                        break
                    self.wfile.write(chunk)
                    self.wfile.flush()
                    time.sleep(0.25)
            return
        self.send_response(404)
        self.end_headers()

    def log_message(self, format, *args):
        sys.stderr.write("sparkle-test-server: " + format % args + "\n")
        sys.stderr.flush()


ThreadingHTTPServer(("127.0.0.1", PORT), Handler).serve_forever()
