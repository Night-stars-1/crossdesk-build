"""Publish or verify the complete client release from trusted Actions artifacts."""

import hashlib
import json
import os
from pathlib import Path
import re
import subprocess
from zipfile import ZipFile

from update_version_manifest import downloads_for_files, merge_release, release_order, version_fields

REPOSITORY = "Night-stars-1/crossdesk-build"
REPO_URL = f"https://github.com/{REPOSITORY}"


def gh(*args, missing=None):
    result = subprocess.run(["gh", *args], text=True, encoding="utf-8", capture_output=True)
    if result.returncode:
        if missing and missing in result.stderr:
            return None
        raise RuntimeError(result.stderr.strip() or f"gh {args[0]} failed")
    return result.stdout.strip()


def release_assets(version, android_version, source_sha):
    artifacts = Path("artifacts")
    android = f"crossdesk-android-arm64-{android_version}"
    files = {f"{android}.apk": artifacts / android / f"{android}.apk"}
    for arch in ("x64", "x86"):
        # Previous builds predate x86. Never publish only half an architecture.
        if arch == "x86" and os.environ["BUILD_RUN_ID"] != os.environ["GITHUB_RUN_ID"] and not any(
                artifacts.glob("crossdesk-win-x86-*")):
            continue
        for edition, extension in (("", "exe"), ("-portable", "zip")):
            name = f"crossdesk-win-{arch}{edition}-{version}"
            files[f"{name}.{extension}"] = artifacts / name / f"{name}.{extension}"
    for arch in ("x64", "arm64"):
        name = f"crossdesk-macos-{arch}-{version}"
        files[f"{name}.pkg"] = artifacts / name / f"{name}.pkg"
    for arch in ("amd64", "arm64"):
        for package in ("crossdesk", "crossdesk-virtual-desktop-xfce"):
            name = f"{package}-linux-{arch}-{version}.deb"
            files[name] = artifacts / f"crossdesk-linux-{arch}-{version}" / name

    for path in files.values():
        if not path.is_file() or path.stat().st_size == 0:
            raise ValueError(f"Missing or empty package {path}")

    with ZipFile(files[f"{android}.apk"]) as archive:
        revision = json.loads(archive.read("assets/SourceMetadata.json"))["revision"]
    if revision != source_sha:
        raise ValueError(f"{android}.apk was built at {revision}, expected {source_sha}")

    return files


def release_summary(source_sha, version):
    # A patch may be published from an already verified build. Use notes for
    # its exact dated version in both the updater and the GitHub Release.
    notes = Path(".github/release-notes") / f"{version}.md"
    if notes.is_file():
        summary = notes.read_text(encoding="utf-8").strip()
        if not summary:
            raise ValueError(f"Empty release notes for {version}")
        return summary

    # Otherwise use the selected build's own release notes.
    path = "apps/desktop/resources/release-notes.json"
    if source_sha == os.environ["GITHUB_SHA"]:
        text = Path(path).read_text(encoding="utf-8")
    else:
        text = gh("api", f"repos/{REPOSITORY}/contents/{path}?ref={source_sha}",
                  "-H", "Accept: application/vnd.github.raw+json")
    entries = json.loads(text)["zh-CN"]
    changes = [line.strip() for line in entries if line.strip() and not line.endswith("更新内容")]
    if not changes:
        raise ValueError("The selected build has no Chinese release notes")
    sections = {"新增": [], "优化": [], "修复": []}
    summary = changes.pop(0)
    for change in changes:
        section = ("修复" if change.startswith("修复") else
                   "优化" if change.startswith(("优化", "改善", "改进", "提高")) else "新增")
        sections[section].append(f"- {change}")
    return "\n\n".join([summary] + [f"## {key}\n\n" + "\n".join(items)
                                    for key, items in sections.items() if items])


def macos_signing_note(version):
    # A later manual publish must describe the original build, even if the
    # configured signing identity has changed since that build ran.
    records = [Path("artifacts") / f"crossdesk-macos-{arch}-{version}" / "macos-signing.txt"
               for arch in ("x64", "arm64")]
    if not any(path.exists() for path in records) and os.environ["BUILD_RUN_ID"] != os.environ["GITHUB_RUN_ID"]:
        return ""  # Older artifacts did not record a signing mode.
    modes = {path.read_text(encoding="utf-8").strip() for path in records}
    if len(modes) != 1:
        raise ValueError("macOS packages have different signing modes or self-signed certificates")
    mode = modes.pop()
    if re.fullmatch(r"self-signed [0-9A-F]{40}", mode):
        return "macOS 应用使用固定的自签名证书。外层 `.pkg` 安装包未签名，未经 Apple 公证。首次切换签名时可能需要重新授权录屏和辅助功能。"
    if mode == "developer-id":
        return "macOS 安装包已使用 Developer ID 签名并通过 Apple 公证。"
    if mode == "ad-hoc":
        return "macOS 应用使用临时签名，安装包未签名、未公证。"
    raise ValueError("Invalid macOS signing record")


def release_notes(summary, tag, downloads, macos_note):
    rows = [
        ("windows-x64", "Windows 安装版", "x64"),
        ("windows-x64-portable", "Windows 便携版", "x64"),
        ("windows-x86", "Windows 安装版", "x86"),
        ("windows-x86-portable", "Windows 便携版", "x86"),
        ("macos-arm64", "macOS", "Apple 芯片（ARM64）"),
        ("macos-x64", "macOS", "Intel（x86_64）"),
        ("linux-amd64", "Linux", "AMD64"),
        ("linux-arm64", "Linux", "ARM64"),
        ("linux-amd64-virtual-desktop-xfce", "Linux Xfce 虚拟桌面", "AMD64"),
        ("linux-arm64-virtual-desktop-xfce", "Linux Xfce 虚拟桌面", "ARM64"),
        ("android-arm64", "Android", "ARM64"),
    ]
    lines = [summary, "", "## 下载", ""]
    if os.environ["BUILD_RUN_ID"] == os.environ["GITHUB_RUN_ID"]:
        windows = "使用测试签名" if os.environ["WINDOWS_TEST_SIGNED"] == "true" else "未签名"
        lines.extend([f"Windows 安装包{windows}。Android APK 使用 Release 签名。", ""])
    if macos_note:
        lines.extend([macos_note, ""])
    lines.extend(["| 平台 | 安装包 | 架构 |", "| --- | --- | --- |"])
    for key, platform, arch in rows:
        if key in downloads:
            asset = downloads[key]
            lines.append(f"| {platform} | [{asset['filename']}]({asset['url']}) | {arch} |")
    releases = json.loads(gh("release", "list", "--repo", REPOSITORY, "--exclude-drafts",
                             "--exclude-pre-releases", "--limit", "100", "--json", "tagName"))
    version = release_order({"version": tag})
    previous = []
    for item in releases:
        candidate = item["tagName"]
        if not re.fullmatch(r"v[0-9.]+(?:-[0-9]+){0,2}", candidate):
            continue
        try:
            order = release_order({"version": candidate})
        except ValueError:
            continue
        if order < version:
            previous.append((order, candidate))
    if previous:
        before = max(previous)[1]
        lines.extend(["", f"[完整变更]({REPO_URL}/compare/{before}...{tag})"])
    return "\n".join(lines) + "\n"


def validate_tag(version, tag):
    # A pushed tag may omit the build date, or use the legacy date-patch order.
    if not tag.startswith("v"):
        raise ValueError("Expected a desktop release tag")
    source, package = version_fields(tag), version_fields(version)
    # The client matches filenames exactly, including any explicit patch suffix.
    if (source["base"] != package["base"] or
            source.get("patch") != package.get("patch") or
            source.get("date") not in (None, package["date"])):
        raise ValueError(f"Release tag {tag} does not match package version {version}")


def main():
    version, android_version, tag, source_sha = (
        os.environ[key] for key in ("VERSION", "ANDROID_VERSION", "RELEASE_TAG", "SOURCE_SHA")
    )
    artifact_version = r"v[0-9]+\.[0-9]+\.[0-9]+(?:-[0-9]{1,4})?-[0-9]{8}"
    if not all(re.fullmatch(artifact_version, value) for value in (version, android_version)):
        raise ValueError("Invalid client artifact version")
    validate_tag(version, tag)
    if not re.fullmatch(r"[a-f0-9]{40}", source_sha):
        raise ValueError("Invalid source commit")

    repository = os.environ["GITHUB_REPOSITORY"]
    if repository != REPOSITORY:
        raise ValueError(f"Expected repository {REPOSITORY}")
    private_key = os.environ.pop("CROSSDESK_UPDATE_PRIVATE_KEY", "")
    public_key = os.environ.get("CROSSDESK_UPDATE_PUBLIC_KEY", "")
    if not private_key or not public_key:
        raise ValueError("An update signing key and matching client public key are required")
    files = release_assets(version, android_version, source_sha)
    macos_note = macos_signing_note(version)
    base = f"{REPO_URL}/releases/download/{tag}/"
    downloads = downloads_for_files(files.values(), base, private_key, public_key, sign_portable=True)
    digests = {entry["filename"]: "sha256:" + entry["sha256"] for entry in downloads.values()}
    if files.keys() != digests.keys():
        raise ValueError("Release files and update metadata do not match")

    title = f"CrossDesk {version.rsplit('-', 1)[0]}"
    summary = release_summary(source_sha, version)
    manifest = merge_release({"downloads": {}}, version, title, summary, downloads)
    manifest["tagName"] = tag
    metadata = Path(os.environ["RUNNER_TEMP"]) / "version.json"
    metadata.write_text(json.dumps(manifest, ensure_ascii=False, indent=2) + "\n", encoding="utf-8")
    files[metadata.name] = metadata
    digests[metadata.name] = "sha256:" + hashlib.sha256(metadata.read_bytes()).hexdigest()

    repo_args = ("--repo", repository)
    ref = gh("api", f"repos/{repository}/git/ref/tags/{tag}", missing="HTTP 404")
    if ref and gh("api", f"repos/{repository}/commits/tags/{tag}", "--jq", ".sha") != source_sha:
        raise ValueError("The release tag points to a different source commit")

    view_args = ("release", "view", tag, *repo_args, "--json", "assets,isDraft,targetCommitish,url")
    existing = gh(*view_args, missing="release not found")
    if existing is None:
        notes = Path(os.environ["RUNNER_TEMP"]) / "client-release-notes.md"
        notes.write_text(release_notes(summary, tag, downloads, macos_note), encoding="utf-8")
        target = ("--verify-tag",) if ref else ("--target", source_sha)
        gh("release", "create", tag, *repo_args, *target, "--draft",
           "--title", title, "--notes-file", str(notes))
        existing = gh(*view_args)

    release = json.loads(existing)
    if not ref and (not release["isDraft"] or release["targetCommitish"] != source_sha):
        raise ValueError("The release has no tag and does not draft the expected source commit")
    uploaded = {asset["name"]: asset for asset in release["assets"]}
    for name in files.keys() & uploaded.keys():
        if release["isDraft"] and uploaded[name]["state"] == "starter":
            gh("release", "delete-asset", tag, name, *repo_args, "--yes")
            del uploaded[name]
        elif uploaded[name]["digest"] != digests[name] or uploaded[name]["state"] != "uploaded":
            raise ValueError(f"The release already has a different or incomplete copy of {name}")

    pending = files.keys() - uploaded.keys()
    if pending:
        if not release["isDraft"]:
            raise ValueError("The published release is incomplete. Use a new release tag.")
        gh("release", "upload", tag, *repo_args, *(str(files[name]) for name in sorted(pending)))
    if release["isDraft"]:
        verified = {
            asset["name"]: asset["digest"]
            for asset in json.loads(gh(*view_args))["assets"] if asset["state"] == "uploaded"
        }
        if any(verified.get(name) != digest for name, digest in digests.items()):
            raise ValueError("The uploaded packages do not match the build artifacts")
        gh("release", "edit", tag, *repo_args, "--draft=false", "--latest")
    published = json.loads(gh("api", f"repos/{repository}/releases/tags/{tag}"))
    assets = {entry["name"]: entry for entry in published["assets"] if entry["state"] == "uploaded"}
    for name, digest in digests.items():
        asset = assets.get(name)
        if not asset or asset["digest"] != digest or asset["browser_download_url"] != base + name:
            raise ValueError(f"Published asset mismatch for {name}")
    print(f"Verified {len(files)} release assets at {published['html_url']}")


if __name__ == "__main__":
    main()
