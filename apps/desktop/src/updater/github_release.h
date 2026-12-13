#pragma once

#include <regex>
#include <string>

namespace crossdesk::release {
inline constexpr char kPage[] = "https://github.com/Night-stars-1/crossdesk-build/releases";
inline constexpr char kLatest[] =
    "https://api.github.com/repos/Night-stars-1/crossdesk-build/releases/latest";

inline bool ValidTag(const std::string& tag) {
  static const std::regex pattern(
      R"(v[0-9]{1,9}\.[0-9]{1,9}\.[0-9]{1,9}((-[0-9]{1,7})?(-[0-9]{8})?|-[0-9]{8}-[0-9]{1,7}))");
  return tag.size() <= 64 && std::regex_match(tag, pattern);
}

// A workflow triggered by a short tag still puts the build date in filenames.
inline bool MatchesVersion(const std::string& tag, const std::string& version) {
  const std::string full = "v" + version;
  if (!ValidTag(tag) || !ValidTag(full)) return false;
  if (full == tag) return true;
  // Legacy Git tags put the date before the patch. Assets use patch-date.
  const auto date = tag.find('-');
  if (date != std::string::npos && tag.find('-', date + 1) == date + 9) {
    return full == tag.substr(0, date) + tag.substr(date + 9) + tag.substr(date, 9);
  }
  return full.size() == tag.size() + 9 && full.compare(0, tag.size(), tag) == 0 &&
         full[tag.size()] == '-' && full.find_first_not_of("0123456789", tag.size() + 1) ==
         std::string::npos;
}

inline std::string Asset(const std::string& tag, const std::string& filename) {
  return std::string(kPage) + "/download/" + tag + "/" + filename;
}

inline bool MatchesAsset(const std::string& url, const std::string& filename,
                         const std::string& version) {
  const std::string prefix = std::string(kPage) + "/download/";
  if (url.compare(0, prefix.size(), prefix) != 0) return false;
  const auto slash = url.find('/', prefix.size());
  if (slash == std::string::npos) return false;
  const auto tag = url.substr(prefix.size(), slash - prefix.size());
  return MatchesVersion(tag, version) && url == Asset(tag, filename);
}
}  // namespace crossdesk::release
