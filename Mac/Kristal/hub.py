"""Local Hub package manager. Only the host's pinned validator runs during discovery."""
from __future__ import annotations

from concurrent.futures import ThreadPoolExecutor
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import time
from urllib.parse import urlsplit
import zipfile

RESOURCES = Path(__file__).resolve().parent
sys.path.insert(0, str(RESOURCES))
from hub_catalog import (BUNDLED_CONTRIBUTORS, OFFICIAL_COLLECTORS, OFFICIAL_UNLISTED, manifest_digest,
                         payload, unique_object, validate, validate_disclosure, validate_listing)

PUBLIC = "https://github.com/2049lab/personos-hub"
LOCAL = dict(id="local", isDefault=False, name="本地安装", address="", issue="")
LIMIT = 2 ** 20
# These protocols are implemented by the host. A manifest cannot choose an entry point.
WORKERS = {slug: {f"connectors/{slug}/{slug}_sync.py", "shared/sync_catalog.py"} for slug in ("hi", "redoc")}
WORKERS["weflow"] = {"connectors/weflow/worker/wechat_sync.py", "connectors/weflow/worker/wechat_reader.py"}


class Issue(Exception):
    pass


def sha(data):
    return hashlib.sha256(data).hexdigest()


def encoded(value):
    return json.dumps(value, ensure_ascii=False, sort_keys=True, separators=(",", ":")).encode()


def decode(data):
    return json.loads(data.decode("utf-8"), object_pairs_hook=unique_object)


def atomic(path, data):
    path.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as out:
        out.write(data)
    os.replace(out.name, path)


def source(value):
    if value.startswith("/"):
        root = Path(value)
        if not root.is_dir() or root.is_symlink():
            raise Issue("请选择包含 index.json 的目录。")
        address = str(root.resolve())
        return dict(id=sha(address.encode()), name=root.name, isDefault=False, address=address, issue="")
    address = value.strip().rstrip("/").removesuffix(".git")
    url = urlsplit(address)
    if (len(address) > 500 or not re.fullmatch(r"https://[A-Za-z0-9.-]+(?::[0-9]+)?(?:/[A-Za-z0-9_.-]+)+", address)
            or not url.hostname or any(part in (".", "..") for part in url.path.split("/"))):
        raise Issue("请粘贴 HTTPS Git 仓库地址，不要附带账号、密码或参数。")
    public = address == PUBLIC
    return dict(id=sha(address.encode()), name="PersonOS Hub" if public else url.netloc + url.path,
                address=address, isDefault=public, issue="")


def check(row):
    if len(encoded(row)) > 65536:
        raise ValueError("Manifest too large")
    validate(row)
    return row


class Catalog(dict):
    """Only the manifest participates in package identity."""

    def __init__(self):
        super().__init__()
        self.disclosures = {}
        self.listings = {}
        self.revision = None


def catalog(data):
    obj = decode(data)
    if (type(obj.get("format")) is not int or obj["format"] != 1 or not isinstance(obj.get("connectors"), list)
            or len(obj["connectors"]) > 512):
        raise ValueError("Invalid index")
    result = Catalog()
    scoped = obj.get("scoped", [])
    if not isinstance(scoped, list) or not 1 <= len(obj["connectors"]) + len(scoped) <= 512:
        raise ValueError("Invalid scoped catalog")
    for row in obj["connectors"] + scoped:
        path = row.pop("manifest")
        check(row)
        slug = row["id"]
        if path != f"connectors/{slug}/connector.json" or slug in result or row["kind"] != "collector":
            raise ValueError("Invalid index entry")
        result[slug] = row
    descriptions = obj.get("disclosures", {})
    if not isinstance(descriptions, dict) or not descriptions.keys() <= result.keys():
        raise ValueError("Unexpected preview")
    result.disclosures = {key: validate_disclosure(value) for key, value in descriptions.items()}
    listings = obj.get("listings", {})
    if not isinstance(listings, dict) or not listings.keys() <= descriptions.keys():
        raise ValueError("Unexpected community listing or missing preview")
    result.listings = {key: validate_listing(value, result[key]) for key, value in listings.items()}
    return result


def request_public(path):
    url = "https://raw.githubusercontent.com/2049lab/personos-hub/main/" + path
    result = subprocess.run(["/usr/bin/curl", "-q", "--proto", "=https", "-fsS", "--connect-timeout", "4",
                             "--max-time", "12",
                             "--max-filesize", str(LIMIT), url], capture_output=True, timeout=15, check=True)
    if len(result.stdout) > LIMIT:
        raise ValueError("Too large")
    return result.stdout


def keychain_unlocked():
    # Query only the lock state. The system Git helper handles all credentials.
    if sys.platform != "darwin":
        return False
    try:
        import ctypes
        security = ctypes.CDLL("/System/Library/Frameworks/Security.framework/Security")
        status = ctypes.c_uint32()
        return security.SecKeychainGetStatus(None, ctypes.byref(status)) == 0 and bool(status.value & 1)
    except (ImportError, OSError, AttributeError):
        return False


def background_git_options(address, cwd, env):
    # Never start a browser, askpass, or arbitrary shell helper. Git still handles
    # its own credentials. A failed background request must not erase a login.
    options = ["-c", "credential.interactive=false", "-c", "credential.helper="]
    result = subprocess.run(["/usr/bin/git", "config", "--get-urlmatch", "credential.helper", address + ".git"],
                            cwd=cwd, env=env, stdin=subprocess.DEVNULL, capture_output=True, timeout=4)
    helper = result.stdout.strip()
    if result.returncode or helper not in (b"osxkeychain", b"cache", b"store"):
        return options
    if helper == b"osxkeychain" and not keychain_unlocked():
        return options
    command = f'!f() {{ if test "$1" = get; then git credential-{helper.decode()} get; fi; }}; f'
    return options + ["-c", "credential.helper=" + command]


def from_git(address, wanted=None, *, background=False, revision=None):
    # Fetch objects only. Do not check out a repository or run hooks, submodules or filters.
    with tempfile.TemporaryDirectory() as tmp:
        options = ["-c", "core.hooksPath=/dev/null", "-c", "protocol.allow=never",
                   "-c", "protocol.https.allow=always", "-c", "http.followRedirects=false"]
        env = {**os.environ, "GIT_TERMINAL_PROMPT": "0", "GIT_LFS_SKIP_SMUDGE": "1"}
        if background:
            deadline = time.monotonic() + 35
            env.update(GIT_ASKPASS="/usr/bin/false", SSH_ASKPASS="/usr/bin/false",
                       GIT_SSH_COMMAND="/usr/bin/false", GCM_INTERACTIVE="never")
            options += background_git_options(address, tmp, env)

        def git(*args):
            timeout = max(0.01, deadline - time.monotonic()) if background else 35
            return subprocess.run(["/usr/bin/git", *options, *args], cwd=tmp, capture_output=True,
                                  env=env, stdin=subprocess.DEVNULL, check=True, timeout=timeout).stdout

        def read(path):
            line = git("ls-tree", "FETCH_HEAD", "--", path)
            if not line.startswith((b"100644 blob ", b"100755 blob ")):
                raise ValueError("Expected a plain file")
            ref = "FETCH_HEAD:" + path
            if int(git("cat-file", "-s", ref)) > LIMIT:
                raise ValueError("Oversized blob")
            return git("cat-file", "blob", ref)

        if background and revision and wanted is None:
            head = git("ls-remote", "--exit-code", "--", address + ".git", "HEAD").split()
            if head == [revision.encode(), b"HEAD"]:
                return None
        git("init", "--bare", "--quiet", "--template=")
        git("fetch", "--quiet", "--no-tags", "--depth=1", "--no-recurse-submodules", "--", address + ".git", "HEAD")
        if wanted is not None:
            return {path: read(path) for path in wanted}
        rows = catalog(read("index.json"))
        rows.revision = git("rev-parse", "--verify", "FETCH_HEAD").decode().strip()
        return rows


def remote(src, files=None, *, background=False, revision=None):
    options = dict(background=True, revision=revision) if background else {}
    try:
        if src["isDefault"]:
            try:
                if files is None:
                    return catalog(request_public("index.json"))
                return {path: request_public(path) for path in files}
            except (OSError, subprocess.SubprocessError):
                # GitHub's raw host may be unavailable even when Git works.
                # Read the whole request from one checkout, never mix partial responses.
                return from_git(PUBLIC, files, **options)
        if src["address"].startswith("/"):
            root = Path(src["address"])
            if files is not None:
                return payload(root, {"runtime": {"files": files}})
            index = root / "index.json"
            if index.resolve() != index or not index.is_file() or index.stat().st_size > LIMIT:
                raise Issue("此目录缺少有效的 index.json。")
            return catalog(index.read_bytes())
        return from_git(src["address"], files, **options)
    except (OSError, subprocess.SubprocessError):
        raise Issue("无法读取仓库。请检查网络、仓库地址及系统 Git 登录权限，也可本地安装 ZIP。")
    except (ValueError, KeyError, AttributeError, TypeError, RecursionError):
        raise Issue("源目录无效或不兼容，请检查 index.json 和采集器格式。")


def local(value):
    path = Path(value)
    if not path.is_absolute() or path.is_symlink():
        raise Issue("请选择本机文件，不支持符号链接。")
    if path.is_dir():
        path = path / "connector.json"
    if path.is_symlink() or not path.is_file():
        raise Issue("文件夹中需要包含 connector.json。")
    if path.name == "connector.json" and path.stat().st_size <= 65536:
        row = check(decode(path.read_bytes()))
        root = path.parent
        if root.name == row["id"] and root.parent.name == "connectors":
            root = root.parent.parent
        return row, payload(root, row)
    if path.suffix.lower() != ".zip" or path.stat().st_size > 16 * LIMIT:
        raise Issue("请选择 connector.json、插件目录或 16 MiB 以内的单插件 ZIP。")
    with zipfile.ZipFile(path) as archive:
        names = archive.namelist()
        if len(names) > 13 or len(set(names)) != len(names):
            raise ValueError("Extra entries")
        def read(name, limit=LIMIT):
            info = archive.getinfo(name)
            if (stat.S_IFMT(info.external_attr >> 16) not in (0, stat.S_IFREG)
                    or info.file_size > limit or info.orig_filename != name or info.flag_bits & 1):
                raise ValueError("Invalid ZIP entry")
            return archive.read(info)
        row = check(decode(read("connector.json", 65536)))
        paths = row.get("runtime", {}).get("files", {})
        if set(names) != {"connector.json", *paths}:
            raise Issue("压缩包有多余或缺少的文件，请用 Hub 打包工具重新生成。")
        files = {p: read(p) for p in paths}
        verify(row, files)
        return row, files


def verify(row, files):
    if {p: sha(b) for p, b in files.items()} != row.get("runtime", {}).get("files", {}):
        raise Issue("文件校验失败，请重新获取插件。")


def snapshot(row):
    """A scheduled Python collector writes snapshots to a private, single-run outbox."""
    spec = row.get("runtime", {})
    files = spec.get("files", {})
    names = {Path(path).name for path in files}
    return (row["id"] not in WORKERS and spec.get("type") == "python-worker-v1"
            and row["collection"] == ["scheduled"] and row["capabilities"] == ["sync"]
            and (set(row["permissions"]) in ({"local-client", "network"}, {"local-client", "selected-files"})
                 or (row["permissions"] == ["local-client"] and "local_scope.py" in names))
            and len(names) == len(files) and "collect.py" in names)


def version(row):
    return tuple(map(int, row["version"].split(".")))


def fetch_catalog(src, *, background=False, revision=None):
    rows = remote(src, background=background, revision=revision)
    if rows is None:
        return {}
    # Only the default market can associate a reviewed upstream with a mirrored package.
    return dict(packages=rows, disclosures=rows.disclosures, listings=rows.listings if src["isDefault"] else {},
                revision=rows.revision)


def refresh_feed(feed, *, background=False):
    src = feed["source"]
    try:
        updates = fetch_catalog(src, background=background, revision=feed.get("revision"))
        issue = ""
    except Issue as exc:
        updates = {}
        issue = str(exc)
    new = dict(feed | updates, source=dict(src, issue=issue))
    if not background or new != feed:
        new["generation"] = os.urandom(12).hex()
    return new


def origin(listing):
    if listing is None:
        return None
    return listing["publisher"], listing["repository"], listing["directory"]


def registered(slug, listing):
    # A missing publisher record in an old feed cannot turn a community ID into an official one.
    if listing is None:
        return slug in OFFICIAL_COLLECTORS
    return slug not in OFFICIAL_COLLECTORS and slug not in OFFICIAL_UNLISTED


def cached_publication(container, row, seed, *, receipt=False):
    """Old caches and receipts recorded no upstream. Recover only known identities."""
    key = "listing" if receipt else "listings"
    slug = row["id"]
    if key not in container:
        if slug in seed and (slug not in seed.listings or seed[slug] == row):
            return seed.listings.get(slug), False
        return None, True
    try:
        if receipt:
            if container[key] is None:
                return None, False
            return validate_listing(container[key], row), False
        if not isinstance(container[key], dict):
            return None, True
        if slug not in container[key]:
            return None, False
        return validate_listing(container[key][slug], row), False
    except (ValueError, KeyError, AttributeError, TypeError):
        # Keep other collectors available and allow removal of the affected receipt.
        return None, True


def read_feeds(path):
    feeds = decode(path.read_bytes()) if path.exists() else []
    if not feeds:
        return [dict(source=source(PUBLIC), packages={})]
    feeds[0]["source"] = dict(source(PUBLIC), issue=feeds[0]["source"]["issue"])
    for feed in feeds[1:]:
        feed["source"]["isDefault"] = False
    return feeds


class Market:
    def __init__(self, root):
        self.root = root
        self.path = root / "sources.json"
        self.seed = catalog((RESOURCES / "hub-index.json").read_bytes())
        self.feeds = read_feeds(self.path)
        self.installed = {p.stem: decode(p.read_bytes()) for p in (root / "installed").glob("*.json")}
        for receipt in self.installed.values():
            src = receipt["source"]
            src["isDefault"] = src["id"] == self.feeds[0]["source"]["id"] and src["address"] == PUBLIC

    def listing(self):
        shown = set()
        for feed in self.feeds:
            src = feed["source"]
            rows = feed["packages"]
            if src["isDefault"]:
                # The shipped catalog works offline. Once refreshed, a removed community
                # package must not reappear just because an older build included it.
                available = {slug: row for slug, row in self.seed.items()
                             if slug not in self.seed.listings or "listings" not in feed or slug in rows}
                rows = available | {
                    key: val for key, val in rows.items() if val.get("runtime") and
                    (key not in self.seed or (self.seed[key].get("runtime") and version(val) > version(self.seed[key])))
                }
            for slug, row in rows.items():
                if slug != row.get("id"):
                    continue
                from_feed = feed["packages"].get(slug) == row
                preview = feed.get("disclosures", {}).get(slug) if from_feed else None
                listing, unknown = None, False
                if src["isDefault"]:
                    if from_feed:
                        listing, unknown = cached_publication(feed, row, self.seed)
                    else:
                        listing = self.seed.listings.get(slug)
                    if not registered(slug, listing):
                        # An invalid replacement must not hide the trusted offline release.
                        if slug not in self.seed or not registered(slug, self.seed.listings.get(slug)):
                            continue
                        row, preview = self.seed[slug], self.seed.disclosures.get(slug)
                        listing, unknown = self.seed.listings.get(slug), False
                entry = self.entry(src, row, preview, listing, unknown)
                if entry["installed"]:
                    shown.add(slug)
                yield entry
        for slug, receipt in self.installed.items():
            if slug not in shown:
                row = receipt["package"]
                listing, unknown = self.installed_publication(receipt)
                entry = self.entry(receipt["source"], row, receipt.get("disclosure"), listing, unknown)
                if receipt["source"]["isDefault"] and not registered(slug, listing):
                    entry["unlisted"] = True
                if entry.get("unlisted") or (listing and "listings" in self.feeds[0]):
                    entry["publicationIssue"] = "默认市场已不再收录此插件。已安装的副本可在这里卸载。"
                yield entry

    def installed_publication(self, receipt):
        if not receipt or not receipt["source"]["isDefault"]:
            return None, False
        return cached_publication(receipt, receipt["package"], self.seed, receipt=True)

    def entry(self, src, row, preview=None, listing=None, unknown=False):
        slug = row["id"]
        spec = row.get("runtime", {})
        digest = manifest_digest(row)
        current = self.installed.get(slug)
        same = bool(current and current["source"]["id"] == src["id"])
        seed = self.seed.get(slug) if registered(slug, self.seed.listings.get(slug)) else None
        bundled = bool(seed and ("runtime" not in seed or slug == "weflow"))
        # Existing independent installations stay on their chosen source even if the
        # same ID is later accepted into the default market. Native slots stay reserved.
        independent = same and not src["isDefault"] and not bundled and slug not in WORKERS
        previous, unverified = self.installed_publication(current if same else None)
        publication_issue = None
        if same and unverified:
            publication_issue = "旧版安装缺少发布者信息。请卸载后重新安装以确认来源。"
        elif unknown:
            publication_issue = "发布者信息不完整，请刷新市场后重试。"
        elif same and origin(listing) != origin(previous):
            publication_issue = "发布者或代码仓库已变更。请先卸载，再确认新的来源。"
        reason = ""
        if row["kind"] != "collector":
            reason = "此包不提供采集功能。"
        elif current and not same:
            reason = "同名插件已由其他来源安装。请先卸载旧插件。"
        elif publication_issue:
            reason = publication_issue
        elif "macos" not in row["platforms"]:
            reason = "请在 iPhone 上配置。"
        elif not spec:
            reason = "随客户端提供。" if bundled else "需要客户端原生支持。"
        elif seed and not src["isDefault"] and src != LOCAL and not independent:
            reason = "其他源不能覆盖默认市场的同名插件。"
        elif snapshot(row):
            if bundled:
                reason = "无法覆盖内置插件。"
        elif slug in WORKERS or spec["type"] == "python-worker-v1":
            if spec["type"] != "python-worker-v1" or set(spec["files"]) != WORKERS.get(slug):
                reason = "客户端不支持此执行入口。"
            elif slug == "weflow" and src["isDefault"] and seed and version(row) <= version(seed):
                reason = "随客户端提供。"
        elif bundled:
            reason = "无法覆盖内置插件。"
        if seed and not independent and version(row) < version(seed):
            reason = "客户端包含较新的版本。"
        if same and (reason or version(row) <= version(current["package"])):
            reason = publication_issue or "已安装当前或较新版本。"
            if row != current["package"] or preview is None or publication_issue:
                preview = current.get("disclosure")
            row, digest = current["package"], current["digest"]
            listing, unknown = previous, unverified
        if row == seed and not publication_issue:
            preview = self.seed.disclosures.get(slug, preview)
        contributor = None
        if src["isDefault"] and bundled and row == seed and not listing and not publication_issue and not unknown:
            contributor = BUNDLED_CONTRIBUTORS.get(slug)
        return dict(id=src["id"] + "/" + slug, package=row, source=src, installed=same,
                    contributor=contributor,
                    bundled=bundled and (src["isDefault"] or same), canInstall=not reason,
                    updateAvailable=same and not reason, reason=reason, digest=digest,
                    listing=listing, listingDigest=sha(encoded(listing)) if listing else None,
                    publisherUnknown=unknown, publicationIssue=publication_issue,
                    installedListing=previous,
                    installedDisclosure=current.get("disclosure") if same else None,
                    installedPermissions=current["package"]["permissions"] if same else None,
                    installedDigest=current["digest"] if same else None,
                    installedVersion=current["package"]["version"] if same else None,
                    installedExtensions=current["package"]["runtime"].get("extensions") if same else None,
                    isLocal=src == LOCAL, active=False, status="", disclosure=preview)

    def install_files(self, entry, paths):
        # These archives replace the download only. Installation and grants remain separate.
        row, src = entry["package"], entry["source"]
        slug = row["id"]
        if (src["isDefault"] and slug in {"cursor", "trae", "copilot"} and row == self.seed.get(slug)
                and not entry["listing"] and not entry["publisherUnknown"] and slug not in self.seed.listings):
            archive = RESOURCES / "AgentPackages" / f"{slug}-{row['version']}.zip"
            if archive.exists():
                manifest, files = local(archive)
                if manifest != row:
                    raise Issue("文件校验失败，请重新获取插件。")
                return files
        return remote(src, paths)

    def run(self, req):
        op = req["op"]
        if op == "list":
            return
        if op == "preview":
            row, _ = local(req["path"])
            item = self.entry(LOCAL, row)
            if not item["canInstall"]:
                raise Issue(item["reason"])
            return item
        if op in ("add", "refresh", "forget"):
            if op == "add":
                src = source(req["address"])
                if any(f["source"]["id"] == src["id"] for f in self.feeds):
                    raise Issue("已添加此源。")
                if len(self.feeds) >= 16:
                    raise Issue("源数量已达上限。")
                self.feeds.append(dict(source=src, generation=os.urandom(12).hex(), **fetch_catalog(src)))
            elif op == "forget":
                self.feeds = [f for f in self.feeds if f["source"]["isDefault"] or f["source"]["id"] != req["source"]]
            else:
                self.feeds = [refresh_feed(feed) for feed in self.feeds]
            atomic(self.path, encoded(self.feeds))
            return
        if op not in ("install", "remove"):
            raise ValueError("Bad request")
        files = {}
        if op == "install" and req.get("path"):
            row, files = local(req["path"])
            entry = self.entry(LOCAL, row)
        else:
            entry = next((v for v in self.listing() if v["id"] == req["id"]), None)
        if (not entry or entry["id"] != req["id"] or entry["digest"] != req["digest"]
                or (op == "install" and req.get("listingDigest") != entry["listingDigest"])):
            raise Issue("插件内容已更改，请重新确认。")
        row = entry["package"]
        slug = row["id"]
        dest = self.root / "installed" / (slug + ".json")
        packages = self.root / "packages" / slug
        grant = self.root / "grants" / (sha(entry["id"].encode()) + ".json")
        if op == "remove":
            if not entry["installed"]:
                raise Issue("插件未安装。")
            grant.unlink(missing_ok=True)
            dest.unlink()
            self.installed.pop(slug)
            shutil.rmtree(packages, ignore_errors=True)
            return
        if not entry["canInstall"]:
            raise Issue(entry["reason"])
        paths = row["runtime"].get("files", {})
        if paths and not entry["isLocal"]:
            files = self.install_files(entry, paths)
        verify(row, files)
        digest = entry["digest"]
        if files:
            stage = packages / digest
            if stage.exists():
                shutil.rmtree(stage)
            stage.mkdir(parents=True)
            for path, data in files.items():
                atomic(stage / Path(path).name, data)
            if slug in ("hi", "redoc"):
                atomic(stage / "sync_defaults.json", (RESOURCES / "sync_defaults.json").read_bytes())
        receipt = dict(source=entry["source"], package=row, digest=digest,
                       disclosure=entry["disclosure"], listing=entry["listing"])
        atomic(dest, encoded(receipt))
        grant.unlink(missing_ok=True)
        self.installed[slug] = receipt
        if files:
            for folder in packages.iterdir():
                if folder.name != digest:
                    shutil.rmtree(folder, ignore_errors=True)


def check_updates(root, lock):
    # sources.json is atomically replaced. No lock during network I/O.
    feeds = read_feeds(root / "sources.json")
    with ThreadPoolExecutor(max_workers=4) as pool:
        results = pool.map(lambda feed: refresh_feed(feed, background=True), feeds)
        changes = {old["source"]["id"]: (old, new) for old, new in zip(feeds, results) if old != new}

    fcntl.flock(lock, fcntl.LOCK_EX)
    market = Market(root)
    # Each manual refresh or re-add changes the generation, even for identical
    # contents. Keep those results and any installs/removals during the check.
    changed = False
    for index, feed in enumerate(market.feeds):
        result = changes.get(feed["source"]["id"])
        if result and result[0] == feed:
            market.feeds[index] = result[1]
            changed = True
    if changed:
        atomic(market.path, encoded(market.feeds))
    return market


def process(root, request):
    with (root / ".lock").open("a") as lock:
        try:
            if request.get("op") == "checkUpdates":
                market = check_updates(root, lock)
                preview = None
            else:
                if request.get("op") != "list":
                    fcntl.flock(lock, fcntl.LOCK_EX)
                market = Market(root)
                preview = market.run(request)
            return dict(entries=list(market.listing()), sources=[f["source"] for f in market.feeds],
                        preview=preview, issue="")
        except Issue as exc:
            return dict(issue=str(exc))


def main():
    os.umask(0o077)
    root = Path(sys.argv[1])
    root.mkdir(parents=True, exist_ok=True)
    result = process(root, json.load(sys.stdin))
    print(json.dumps(result, ensure_ascii=False))


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, TypeError, KeyError, AttributeError, RuntimeError, zipfile.BadZipFile):
        print(json.dumps(dict(issue="无法读取插件，请检查格式、文件权限和完整性。")))
