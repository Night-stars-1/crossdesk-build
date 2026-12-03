#ifndef CROSSDESK_TURN_DIAGNOSTICS_H_
#define CROSSDESK_TURN_DIAGNOSTICS_H_

#include <minirtc.h>

#include <string_view>

namespace crossdesk {

inline std::string_view TurnDiagnosticEvent(const MiniRtcLogRecord* record) {
  if (!record || !record->source_file || !record->message) return {};
  std::string_view source(record->source_file);
  const auto slash = source.find_last_of("/\\");
  if (slash != source.npos) source.remove_prefix(slash + 1);
  constexpr std::string_view prefix = "ICE relay stream=";
  const std::string_view text(record->message, record->message_size);
  if (source == "ice_agent.cpp" && text.substr(0, prefix.size()) == prefix)
    return text;
  return {};
}

}  // namespace crossdesk

#endif
