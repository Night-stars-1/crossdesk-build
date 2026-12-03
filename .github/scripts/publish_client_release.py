"""Publish or verify the complete client release from trusted Actions artifacts."""

import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
from zipfile import ZipFile


def gh(*args, missing=None):
    result = subprocess.run(["gh", *args], text=True, encoding="utf-8", capture_output=True)
    if result.returncode:
        if missing and missing in result.stderr:
            return None
        raise RuntimeError(result.stderr.strip() or f"gh {args[0]} failed")
    return result.stdout.strip()


def release_assets(version, ios_version, android_version, source_sha):
    artifacts = Path("artifacts")
    windows = f"crossdesk-win-x64-{version}"
    portable = f"crossdesk-win-x64-portable-{version}"
    ios = f"crossdesk-ios-arm64-unsigned-{ios_version}"
    android = f"crossdesk-android-arm64-{android_version}"
    files = {
        f"{windows}.exe": artifacts / windows / f"{windows}.exe",
        f"{portable}.zip": artifacts / portable / f"{portable}.zip",
        f"{ios}.zip": artifacts / ios / f"{ios}.zip",
        f"{android}.apk": artifacts / android / f"{android}.apk",
    }
    for arch in ("x64", "arm64"):
        name = f"crossdesk-macos-{arch}-{version}"
        files[f"{name}.pkg"] = artifacts / name / f"{name}.pkg"
    for arch in ("amd64", "arm64"):
        for package in ("crossdesk", "crossdesk-virtual-desktop-xfce"):
            name = f"{package}-linux-{arch}-{version}.deb"
            files[name] = artifacts / f"crossdesk-linux-{arch}-{version}" / name
    for target in ("desktop", "mobile"):
        name = f"crossdesk-harmony-{target}-arm64-unsigned"
        files[f"{name}-{version}.hap"] = artifacts / name / "entry-default-unsigned.hap"

    for path in files.values():
        if not path.is_file() or path.stat().st_size == 0:
            raise ValueError(f"Missing or empty package {path}")

    for name, metadata in (
        (f"{android}.apk", "assets/SourceMetadata.json"),
        (f"{ios}.zip", f"{ios}/SourceMetadata.json"),
    ):
        with ZipFile(files[name]) as archive:
            revision = json.loads(archive.read(metadata))["revision"]
        if revision != source_sha:
            raise ValueError(f"{name} was built at {revision}, expected {source_sha}")

    staged = Path(os.environ["RUNNER_TEMP"]) / "client-release-files"
    staged.mkdir(exist_ok=True)
    for name, path in files.items():
        if path.name != name:
            files[name] = Path(shutil.copyfile(path, staged / name))
    return files


def release_notes(version, repo, source_sha):
    from_current_run = os.environ["BUILD_RUN_ID"] == os.environ["GITHUB_RUN_ID"]
    windows = "安装版使用测试签名" if os.environ["WINDOWS_TEST_SIGNED"] == "true" else "安装版未签名"
    macos = "已签名并通过 Apple 公证" if os.environ["MACOS_SIGNED"] == "true" else "安装包未签名、未公证"
    if not from_current_run:
        windows = macos = "签名状态见原构建记录"
    return f"""CrossDesk {version} 多平台构建。下载包见下方 **Assets**。

| 平台 | 下载包 | 签名 |
| --- | --- | --- |
| Windows x64 | 安装版和便携版 | {windows} |
| macOS | Apple 芯片和 Intel 版 | {macos} |
| Linux | AMD64 和 ARM64 的 DEB，另有 XFCE 虚拟桌面包 | |
| Android ARM64 | Release APK | 已使用仓库的发布密钥签名 |
| iOS ARM64 | 含 .app 的 ZIP | 真机安装前需签名 |
| 鸿蒙 ARM64 | 桌面端和移动端 HAP | 真机安装前需签名 |

[对应源码]({repo}/tree/{source_sha}) · [GitHub Actions 构建记录]({repo}/actions/runs/{os.environ['BUILD_RUN_ID']})
"""


def main():
    version, ios_version, android_version, tag, source_sha = (
        os.environ[key] for key in ("VERSION", "IOS_VERSION", "ANDROID_VERSION", "RELEASE_TAG", "SOURCE_SHA")
    )
    artifact_version = r"v\d+\.\d+\.\d+(?:-\d+)?-\d{8}"
    if not all(re.fullmatch(artifact_version, value) for value in (version, ios_version, android_version)):
        raise ValueError("Invalid client artifact version")
    if not re.fullmatch(r"(?:android-)?v\d+\.\d+\.\d+(?:-\d+){0,2}", tag):
        raise ValueError("Invalid release tag")
    if not re.fullmatch(r"[a-f0-9]{40}", source_sha):
        raise ValueError("Invalid source commit")

    files = release_assets(version, ios_version, android_version, source_sha)
    digests = {}
    for name, path in files.items():
        with path.open("rb") as stream:
            digests[name] = "sha256:" + hashlib.file_digest(stream, "sha256").hexdigest()

    repository = os.environ["GITHUB_REPOSITORY"]
    repo_args = ("--repo", repository)
    ref = gh("api", f"repos/{repository}/git/ref/tags/{tag}", missing="HTTP 404")
    if ref and gh("api", f"repos/{repository}/commits/tags/{tag}", "--jq", ".sha") != source_sha:
        raise ValueError("The release tag points to a different source commit")

    view_args = ("release", "view", tag, *repo_args, "--json", "assets,isDraft,targetCommitish,url")
    existing = gh(*view_args, missing="release not found")
    if existing is None:
        repo_url = f"{os.environ['GITHUB_SERVER_URL']}/{repository}"
        notes = Path(os.environ["RUNNER_TEMP"]) / "client-release-notes.md"
        notes.write_text(release_notes(version, repo_url, source_sha), encoding="utf-8")
        target = ("--verify-tag",) if ref else ("--target", source_sha)
        gh("release", "create", tag, *repo_args, *target, "--draft",
           "--title", f"CrossDesk {version.rsplit('-', 1)[0]}", "--notes-file", str(notes))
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
    print(f"Verified {len(files)} release assets at {release['url']}")


if __name__ == "__main__":
    main()
