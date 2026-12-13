package cn.crossdesk.mobile;

import org.json.JSONArray;
import org.json.JSONException;
import org.json.JSONObject;
import java.nio.charset.StandardCharsets;
import java.time.LocalDate;
import java.time.format.DateTimeFormatter;
import java.time.format.DateTimeParseException;
import java.util.regex.Matcher;
import java.util.regex.Pattern;

/** Convert a public GitHub Release to the small manifest shared by the native version checks. */
final class GitHubRelease {
    private static final String REPOSITORY = "Night-stars-1/crossdesk-build";
    static final String LATEST = "https://api.github.com/repos/" + REPOSITORY + "/releases/latest";
    static final String PAGE = "https://github.com/" + REPOSITORY + "/releases";
    private static final String PLATFORM = "android-arm64";
    private static final String PREFIX = "crossdesk-" + PLATFORM + "-";
    private static final Pattern VERSION = Pattern.compile(
            "v[0-9]{1,9}(?:\\.[0-9]{1,9}){2}(?:(?:-[0-9]{1,7})?(?:-([0-9]{8}))?|-([0-9]{8})-[0-9]{1,7})");

    private GitHubRelease() {}

    private static boolean validVersion(String value) {
        Matcher match = VERSION.matcher(value);
        if (!match.matches()) return false;
        try {
            String date = match.group(1) != null ? match.group(1) : match.group(2);
            if (date != null) LocalDate.parse(date, DateTimeFormatter.BASIC_ISO_DATE);
            return true;
        } catch (DateTimeParseException invalidDate) {
            return false;
        }
    }

    static byte[] manifest(byte[] response) throws JSONException {
        JSONObject release = new JSONObject(new String(response, StandardCharsets.UTF_8));
        String tag = release.getString("tag_name");
        if (!Boolean.FALSE.equals(release.opt("draft")) || !Boolean.FALSE.equals(release.opt("prerelease"))
                || !validVersion(tag) || !(PAGE + "/tag/" + tag).equals(release.opt("html_url"))) return null;

        // The APK has its own version. Never use the desktop tag as a substitute.
        JSONArray assets = release.getJSONArray("assets");
        JSONObject android = null;
        for (int i = 0; i < assets.length(); ++i) {
            JSONObject asset = assets.getJSONObject(i);
            String name = asset.getString("name");
            if (!name.startsWith(PREFIX) || !name.endsWith(".apk")) continue;
            String version = name.substring(PREFIX.length(), name.length() - ".apk".length());
            if (!validVersion(version) || !"uploaded".equals(asset.opt("state"))
                    || asset.optLong("size", 0) <= 0) continue;
            String url = PAGE + "/download/" + tag + "/" + name;
            if (!url.equals(asset.opt("browser_download_url"))) continue;
            if (android != null) {
                // Multiple candidates are ambiguous. Leave only the desktop check available.
                android = null;
                break;
            }
            android = new JSONObject().put("version", version);
        }
        JSONObject downloads = new JSONObject();
        if (android != null) downloads.put(PLATFORM, android);
        return new JSONObject().put("version", tag).put("downloads", downloads)
                .toString().getBytes(StandardCharsets.UTF_8);
    }

    static String androidDownload(byte[] manifest) {
        try {
            JSONObject info = new JSONObject(new String(manifest, StandardCharsets.UTF_8));
            String tag = info.getString("version");
            String version = info.getJSONObject("downloads").getJSONObject(PLATFORM).getString("version");
            if (!validVersion(tag) || !validVersion(version)) return PAGE;
            return PAGE + "/download/" + tag + "/" + PREFIX + version + ".apk";
        } catch (JSONException unavailable) {
            return PAGE;
        }
    }
}
