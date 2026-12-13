#include "linux_update_download.h"

#include <fstream>

namespace crossdesk {
std::string LinuxDownloadPlatform(const std::string& architecture,
                                  const std::filesystem::path& executable_dir) {
  if ((architecture != "amd64" && architecture != "arm64") || executable_dir.empty())
    return {};
  std::string package_name = "crossdesk";
  const auto marker = executable_dir / "package-name";
  std::error_code error;
  const bool has_marker = std::filesystem::exists(marker, error);
  if (error) return {};
  if (has_marker) {
    std::ifstream file(marker);
    if (!std::getline(file, package_name)) return {};
  }
  std::string key = "linux-" + architecture;
  if (package_name == "crossdesk-virtual-desktop-xfce") {
    key += "-virtual-desktop-xfce";
  } else if (package_name != "crossdesk") {
    return {};
  }

  return key;
}
}  // namespace crossdesk
