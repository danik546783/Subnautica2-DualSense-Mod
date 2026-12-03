#include "Profiles.hpp"

#include <windows.h>

#include <algorithm>
#include <cmath>
#include <fstream>
#include <set>

namespace profiles {
namespace {

constexpr std::size_t MaxJsonBytes = 256 * 1024;
constexpr std::size_t MaxParameters = 500;

std::optional<Label> ReadLabel(const picojson::value& entry)
{
    if (!entry.is<Values>()) {
        return std::nullopt;
    }
    const auto& en = entry.get("label_en");
    const auto& ru = entry.get("label_ru");
    if (!en.is<std::string>() || !ru.is<std::string>() || en.get<std::string>().empty() || ru.get<std::string>().empty()) {
        return std::nullopt;
    }
    return Label{en.get<std::string>(), ru.get<std::string>()};
}

picojson::value NormalizeValue(const Parameter& parameter, const picojson::value& value)
{
    if (parameter.toggle) {
        return value.is<bool>() ? value : parameter.initial;
    }
    if (!value.is<double>() || !std::isfinite(value.get<double>())) {
        return parameter.initial;
    }
    const double input = std::clamp(value.get<double>(), parameter.min, parameter.max);
    const double ticks = std::round((input - parameter.min) / parameter.step);
    return picojson::value(std::clamp(parameter.min + ticks * parameter.step, parameter.min, parameter.max));
}

} // namespace

std::optional<Values> ReadObject(const fs::path& path)
{
    std::ifstream input(path, std::ios::binary);
    if (!input) {
        return std::nullopt;
    }
    std::string bytes(MaxJsonBytes + 1, '\0');
    input.read(bytes.data(), static_cast<std::streamsize>(bytes.size()));
    if (!input.eof() || input.bad()) {
        return std::nullopt;
    }
    bytes.resize(static_cast<std::size_t>(input.gcount()));
    auto first = bytes.cbegin();
    if (bytes.compare(0, 3, "\xEF\xBB\xBF") == 0) {
        first += 3;
    }
    picojson::value parsed;
    if (!picojson::parse(parsed, first, bytes.cend()).empty() || !parsed.is<Values>()
        || std::find_if(first, bytes.cend(), [](char ch) { return ch != ' ' && ch != '\t' && ch != '\r' && ch != '\n'; }) != bytes.cend()) {
        return std::nullopt;
    }
    return std::move(parsed.get<Values>());
}

std::optional<Schema> ReadSchema(const fs::path& path)
{
    auto root = ReadObject(path);
    if (!root) {
        return std::nullopt;
    }
    const picojson::value document(std::move(*root));
    const auto& parameters = document.get("parameters");
    const auto& presets = document.get("presets");
    const auto& strings = document.get("strings");
    if (!parameters.is<picojson::array>() || !presets.is<picojson::array>() || !strings.is<Values>()
        || parameters.get<picojson::array>().size() > MaxParameters) {
        return std::nullopt;
    }

    Schema schema;
    std::set<std::string> keys{"language"};
    for (const auto& entry : parameters.get<picojson::array>()) {
        const auto label = ReadLabel(entry);
        if (!label) {
            return std::nullopt;
        }
        const auto& key = entry.get("key");
        const auto& type = entry.get("type");
        const auto& initial = entry.get("default");
        const auto& min = entry.get("min");
        const auto& max = entry.get("max");
        const auto& step = entry.get("step");
        if (!key.is<std::string>() || key.get<std::string>().empty() || !type.is<std::string>()
            || !min.is<double>() || !max.is<double>() || !step.is<double>()) {
            return std::nullopt;
        }
        const bool toggle = type.get<std::string>() == "toggle";
        const double steps = (max.get<double>() - min.get<double>()) / step.get<double>();
        if ((toggle && !initial.is<bool>()) || (!toggle && (type.get<std::string>() != "slider" || !initial.is<double>()))
            || !std::isfinite(steps) || steps < 0 || step.get<double>() <= 0 || steps > 10000
            || !keys.insert(key.get<std::string>()).second) {
            return std::nullopt;
        }
        Parameter parameter{key.get<std::string>(), toggle, min.get<double>(), max.get<double>(), step.get<double>(), initial, *label};
        parameter.initial = NormalizeValue(parameter, initial);
        schema.parameters.push_back(std::move(parameter));
    }
    for (const auto& entry : presets.get<picojson::array>()) {
        const auto label = ReadLabel(entry);
        if (!label) {
            return std::nullopt;
        }
        const auto& file = entry.get("file");
        if (!file.is<std::string>()) {
            return std::nullopt;
        }
        const auto filename = fs::u8path(file.get<std::string>());
        if (filename != filename.filename() || filename.extension() != ".json") {
            return std::nullopt;
        }
        schema.presets.push_back({filename, *label});
    }
    for (const auto& [key, entry] : strings.get<Values>()) {
        if (auto label = ReadLabel(entry)) {
            schema.strings.emplace(key, std::move(*label));
        }
    }
    return schema;
}

Values Normalize(const Schema& schema, const Values& input, const std::string& fallbackLanguage)
{
    auto language = input.find("language");
    std::string selected = fallbackLanguage == "ru" ? "ru" : "en";
    if (language != input.end() && language->second.is<std::string>()) {
        const auto& value = language->second.get<std::string>();
        if (value == "en" || value == "ru") {
            selected = value;
        }
    }
    Values values{{"language", picojson::value(selected)}};
    for (const auto& parameter : schema.parameters) {
        const auto found = input.find(parameter.key);
        values[parameter.key] = found == input.end() ? parameter.initial : NormalizeValue(parameter, found->second);
    }
    return values;
}

bool WriteObject(const fs::path& path, const Values& values, bool replace)
{
    // Keep the staging file on the same volume so the reader sees one complete profile.
    auto temporary = path;
    temporary += L"." + std::to_wstring(GetCurrentProcessId()) + L"." + std::to_wstring(GetCurrentThreadId()) + L".tmp";
    std::ofstream output(temporary, std::ios::binary | std::ios::trunc);
    if (output) {
        output << picojson::value(values).serialize(true);
        output.close();
        const DWORD flags = MOVEFILE_WRITE_THROUGH | (replace ? MOVEFILE_REPLACE_EXISTING : 0);
        if (output && MoveFileExW(temporary.c_str(), path.c_str(), flags)) {
            return true;
        }
    }
    DeleteFileW(temporary.c_str());
    return false;
}

} // namespace profiles
