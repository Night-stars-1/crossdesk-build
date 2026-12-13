/*
 * @Author: DI JUNKUN
 * @Date: 2025-11-11
 * Copyright (c) 2025 by DI JUNKUN, All Rights Reserved.
 */

#include "version_checker.h"

#include <nlohmann/json.hpp>

#include "rd_log.h"
#include "linux_update_download.h"
#include "updater/github_release.h"
#ifndef __OHOS__
#include "updater/update_core.h"
#include "updater/update_platform.h"
#endif

#include <filesystem>
#include <stdexcept>
#include <string>

namespace crossdesk {
namespace {
using Json = nlohmann::json;
constexpr size_t kMaxMetadata = 1024 * 1024;

HttpProxyResult Fetch(const HttpProxyRoute& proxy, const std::string& url,
                      bool redirects, std::string& body) {
  return GetViaProxy(proxy, url, redirects, 15, [&](const char* data, size_t length) {
    if (length > kMaxMetadata - body.size()) return false;
    body.append(data, length);
    return true;
  });
}

#ifndef __OHOS__
std::string DownloadPlatform() {
#if defined(__linux__)
  std::string arch;
#if defined(__x86_64__)
  arch = "amd64";
#elif defined(__aarch64__)
  arch = "arm64";
#endif
  std::error_code error;
  const auto executable = std::filesystem::read_symlink("/proc/self/exe", error);
  return error ? std::string{} : LinuxDownloadPlatform(arch, executable.parent_path());
#elif CROSSDESK_PORTABLE
  return updater::PlatformKey(updater::ExecutablePath(), true);
#else
  return updater::PlatformKey(updater::ExecutablePath());
#endif
}

void SelectPackage(const Json& assets, const std::string& tag,
                   const HttpProxyRoute& proxy, VersionInfo& info) {
  const auto platform = DownloadPlatform();
  if (platform.empty()) return;
  const Json* package = nullptr;
  const Json* metadata = nullptr;
  for (const auto& asset : assets) {
    if (asset.at("state") != "uploaded") continue;
    const auto name = asset.at("name").get<std::string>();
    if (asset.at("browser_download_url") != release::Asset(tag, name)) continue;
    if (name == "version.json") {
      metadata = &asset;
      continue;
    }
    const auto start = name.rfind("-v");
    const auto end = name.rfind('.');
    if (start == std::string::npos || end == std::string::npos || start + 2 >= end) continue;
    const auto version = name.substr(start + 2, end - start - 2);
    if (!release::MatchesVersion(tag, version) ||
        name != updater::ExpectedFilename(platform, version)) continue;
    if (package) throw std::runtime_error("Ambiguous GitHub release package");
    package = &asset;
    info.version = version;
    info.download_url = release::Asset(tag, name);
  }
  // Older releases and portable builds have a direct manual download.
  // Only a matching, signed asset may enter the native installation flow.
  if (!package || !metadata || platform.find("portable") != std::string::npos ||
      updater::PublicKey().empty() || !IsNewerVersion(updater::BuildVersion(), info.version))
    return;
  try {
    std::string body;
    const auto result = Fetch(proxy, release::Asset(tag, "version.json"), true, body);
    if (!result.ok || body.size() != metadata->at("size").get<size_t>() ||
        metadata->at("digest") != "sha256:" + updater::Sha256(body))
      throw std::runtime_error("Cannot verify GitHub update metadata");
    const auto manifest = Json::parse(body);
    const auto latest = ParseVersionInfo(manifest);
    const auto& entry = manifest.at("downloads").at(platform);
    const auto envelope = entry.at("update").dump();
    const auto signed_package = updater::VerifyEnvelope(
        envelope, updater::PublicKey(), platform, updater::BuildVersion());
    if (!latest || latest->version != info.version || manifest.at("tagName") != tag ||
        signed_package.version != info.version || signed_package.url != info.download_url ||
        signed_package.size != package->at("size").get<std::uint64_t>() ||
        package->at("digest") != "sha256:" + signed_package.sha256)
      throw std::runtime_error("GitHub asset does not match the signed update");
    info.update_envelope = envelope;
    if (!latest->release_notes.empty()) info.release_notes = latest->release_notes;
  } catch (const std::exception& e) {
    LOG_WARN("Automatic installation unavailable: {}", e.what());
  }
}
#endif
}  // namespace

UpdateCheckResult CheckUpdateViaProxy(const HttpProxyRoute& proxy) {
  std::string body;
  const auto result = Fetch(proxy, release::kLatest, false, body);
  if (!result.ok) {
    LOG_WARN("GitHub release check failed: CONNECT={} HTTP={}", result.connect_status, result.status);
    return result.certificate_error ? UpdateCheckError::CertificateVerification : UpdateCheckError::Failed;
  }
  try {
    const auto github = Json::parse(body);
    const auto tag = github.at("tag_name").get<std::string>();
    const auto& assets = github.at("assets");
    if (!release::ValidTag(tag) || !assets.is_array() || github.at("draft") != false ||
        github.at("prerelease") != false ||
        github.at("html_url") != std::string(release::kPage) + "/tag/" + tag)
      throw std::runtime_error("Unexpected GitHub release");
    auto info = ParseVersionInfo({{"version", tag}, {"releaseName", github.at("name")},
                                  {"releaseNotes", github.at("body")},
                                  {"releaseDate", github.at("published_at").get<std::string>().substr(0, 10)}});
    if (!info) return UpdateCheckError::Failed;
    info->download_url = release::kPage;
#ifndef __OHOS__
    SelectPackage(assets, tag, proxy, *info);
#endif
    LOG_INFO("GitHub release {}: signed update available={}", tag, !info->update_envelope.empty());
    return *info;
  } catch (const std::exception& e) {
    LOG_WARN("Invalid GitHub release: {}", e.what());
    return UpdateCheckError::Failed;
  }
}

UpdateCheckResult CheckUpdate() { return CheckUpdateViaProxy({}); }

}  // namespace crossdesk
