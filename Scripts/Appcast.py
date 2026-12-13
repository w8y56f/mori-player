"""Generate and publish a signed Sparkle appcast after verifying the GitHub asset."""
import base64
from datetime import datetime
from email.utils import format_datetime
from hashlib import sha256
from html import escape
import json
from pathlib import Path
import subprocess
import tempfile
import xml.etree.ElementTree as XML

NAMESPACE = "http://www.andymatuschak.org/xml-namespaces/sparkle"
XML.register_namespace("sparkle", NAMESPACE)
BRANCH = "updates"
ACCOUNT = "mori-player-release"


def endpoint(repository):
    return f"https://raw.githubusercontent.com/{repository}/{BRANCH}/appcast.xml"


def sparkle_key(run, tools, account=ACCOUNT):
    key = run(str(tools / "generate_keys"), "--account", account, "-p")
    if len(base64.b64decode(key, validate=True)) != 32:
        raise SystemExit("Invalid Sparkle public key.")
    return key


def write_appcast(run, signer, destination, archive, url, version, build, minimum_os,
                  notes, published, account=ACCOUNT):
    signature = run(str(signer), "--account", account, "-p", str(archive))
    if len(base64.b64decode(signature, validate=True)) != 64:
        raise SystemExit("Invalid Sparkle archive signature.")
    root = XML.Element("rss", version="2.0")
    channel = XML.SubElement(root, "channel")
    XML.SubElement(channel, "title").text = "Mori Player Updates"
    item = XML.SubElement(channel, "item")
    XML.SubElement(item, "title").text = f"Mori Player {version}"
    XML.SubElement(item, "pubDate").text = format_datetime(published)
    XML.SubElement(item, f"{{{NAMESPACE}}}version").text = str(build)
    XML.SubElement(item, f"{{{NAMESPACE}}}shortVersionString").text = version
    XML.SubElement(item, f"{{{NAMESPACE}}}minimumSystemVersion").text = minimum_os
    XML.SubElement(item, "description").text = f'<pre style="white-space: pre-wrap">{escape(notes)}</pre>'
    XML.SubElement(item, "enclosure", {
        "url": url,
        "length": str(archive.stat().st_size),
        "type": "application/octet-stream",
        f"{{{NAMESPACE}}}edSignature": signature,
    })
    XML.indent(root)
    XML.ElementTree(root).write(destination, encoding="utf-8", xml_declaration=True)
    run(str(signer), "--account", account, str(destination))
    run(str(signer), "--account", account, "--verify", str(destination))


def current_feed(run, repository):
    run("gh", "api", f"repos/{repository}/branches/{BRANCH}", "--jq", ".name")
    path = f"repos/{repository}/contents/appcast.xml"
    result = subprocess.run(["gh", "api", "-X", "GET", path, "-f", f"ref={BRANCH}"],
                            capture_output=True, text=True)
    if result.returncode:
        if "(HTTP 404)" in result.stderr:
            return None, None
        raise SystemExit(result.stderr.strip())
    response = json.loads(result.stdout)
    return response["sha"], base64.b64decode(response["content"])


def require_new_build(run, tools, previous, build, directory):
    if previous is None:
        return
    previous_feed = directory / "previous.xml"
    previous_feed.write_bytes(previous)
    run(str(tools / "sign_update"), "--account", ACCOUNT, "--verify", str(previous_feed))
    previous_build = int(XML.fromstring(previous).findtext(f"./channel/item/{{{NAMESPACE}}}version"))
    if int(build) <= previous_build:
        raise SystemExit("The appcast already contains this build number or a newer build.")


def check_release_build(run, repository, tools, manifest):
    if sparkle_key(run, tools) != manifest.get("sparkle_key"):
        raise SystemExit("The Keychain signing key differs from the packaged Sparkle public key.")
    _, previous = current_feed(run, repository)
    with tempfile.TemporaryDirectory(prefix="mori-appcast-") as directory:
        require_new_build(run, tools, previous, manifest["build"], Path(directory))


def publish_feed(run, git, repository, tools, manifest, archive):
    if not manifest["notarized"] or not manifest.get("sparkle_key"):
        raise SystemExit("Only notarized Sparkle packages can enter the update feed.")
    if sparkle_key(run, tools) != manifest["sparkle_key"]:
        raise SystemExit("The Keychain signing key differs from the packaged Sparkle public key.")
    tag = manifest["tag"]
    release = json.loads(run("gh", "release", "view", tag, "--repo", repository,
                             "--json", "isDraft,isPrerelease,publishedAt,assets,body"))
    if release["isDraft"] or release["isPrerelease"]:
        raise SystemExit("Only published stable releases can enter the update feed.")
    refs = git("ls-remote", "origin", f"refs/tags/{tag}", f"refs/tags/{tag}^{{}}")
    commits = [line.split()[0] for line in refs.splitlines()]
    if not commits or commits[-1] != manifest["commit"]:
        raise SystemExit("The remote tag does not resolve to the packaged commit.")
    asset = next((asset for asset in release["assets"] if asset["name"] == archive.name), None)
    if asset is None or asset["size"] != archive.stat().st_size:
        raise SystemExit("The GitHub release is missing the expected DMG.")
    sha, previous = current_feed(run, repository)
    with tempfile.TemporaryDirectory(prefix="mori-appcast-") as directory:
        directory = Path(directory)
        run("gh", "release", "download", tag, "--repo", repository,
            "--pattern", archive.name, "--dir", str(directory))
        downloaded = directory / archive.name
        if sha256(downloaded.read_bytes()).hexdigest() != manifest["sha256"]:
            raise SystemExit("The downloaded GitHub DMG differs from the local package.")
        appcast = directory / "appcast.xml"
        published_at = datetime.fromisoformat(release["publishedAt"].replace("Z", "+00:00"))
        write_appcast(run, tools / "sign_update", appcast, archive,
                      f"https://github.com/{repository}/releases/download/{tag}/{archive.name}",
                      manifest["version"], manifest["build"], manifest["minimum_os"],
                      release["body"], published_at)
        content = appcast.read_bytes()
        if previous == content:
            print(f"Appcast already published at {endpoint(repository)}")
            return
        require_new_build(run, tools, previous, manifest["build"], directory)
        payload = {"branch": BRANCH, "message": f"Publish Mori Player update {tag}",
                   "content": base64.b64encode(content).decode("ascii")}
        if sha is not None:
            payload["sha"] = sha
        request = directory / "request.json"
        request.write_text(json.dumps(payload), encoding="utf-8")
        run("gh", "api", "-X", "PUT", f"repos/{repository}/contents/appcast.xml",
            "--input", str(request), "--jq", ".commit.sha")
        _, published = current_feed(run, repository)
        if published != content:
            raise SystemExit("GitHub did not return the expected signed appcast.")
        print(f"Published {endpoint(repository)}")
