/*
 * @Author: DI JUNKUN
 * @Date: 2026-10-08
 * Copyright (c) 2026 by DI JUNKUN, All Rights Reserved.
 */

#ifndef _LINUX_UPDATE_DOWNLOAD_H_
#define _LINUX_UPDATE_DOWNLOAD_H_

#include <filesystem>
#include <string>

namespace crossdesk {
// A source build without a package marker may offer the ordinary DEB for
// manual download. Only an actual installed package can use the updater.
std::string LinuxDownloadPlatform(const std::string& architecture,
                                  const std::filesystem::path& executable_dir);
}  // namespace crossdesk
#endif
