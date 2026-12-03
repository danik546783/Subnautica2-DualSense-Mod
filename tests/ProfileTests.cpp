#include "Profiles.hpp"

#include <windows.h>

#include <cmath>
#include <fstream>
#include <iostream>
#include <stdexcept>

namespace {

void Require(bool condition, const char* message)
{
    if (!condition) {
        throw std::runtime_error(message);
    }
}

void VerifyProfiles(const profiles::fs::path& mod)
{
    const auto schema = profiles::ReadSchema(mod / L"schema.json");
    Require(schema.has_value(), "Expected a readable schema");
    Require(schema->parameters.size() >= 14 && schema->presets.size() == 3, "Missing settings or presets");
    const auto defaults = profiles::Normalize(*schema, {});
    Require(defaults.at("language").get<std::string>() == "en", "Expected English default");
    Require(std::abs(defaults.at("tadpole_engine_rumble").get<double>() - 0.012) < 1e-8, "Unexpected Tadpole default");
    Require(defaults.at("enable_tools_feedback").get<bool>(), "Unexpected tools default");
    const auto migrated = profiles::Normalize(*schema, {
        {"tadpole_trigger_detent_force", picojson::value(4.0)},
        {"tadpole_kickdown_buzz", picojson::value(1.0)},
    });
    Require(migrated.at("impact_trigger_force").get<double>() == 7, "Old profiles must get the default impact force");
    Require(migrated.count("tadpole_trigger_detent_force") == 0 && migrated.count("tadpole_kickdown_buzz") == 0,
        "Obsolete trigger settings must be ignored");
    for (const auto& preset : schema->presets) {
        const auto input = profiles::ReadObject(mod / L"profiles" / preset.file);
        Require(input.has_value(), "Unreadable built-in preset");
        Require(profiles::Normalize(*schema, *input).size() == defaults.size(), "Incomplete preset");
        Require(input->count("impact_trigger_force") == 1, "Preset must specify an impact force");
        Require(!preset.label.ru.empty(), "Missing Russian preset name");
    }

    profiles::Schema extended = *schema;
    extended.parameters.push_back({"test_extra_toggle", true, 0, 1, 1, picojson::value(false), {"Extra", "Дополнительно"}});
    const auto input = profiles::Values{
        {"language", picojson::value("ru")},
        {"impact_trigger_force", picojson::value(30.0)},
        {"aquaglider_rumble", picojson::value(-0.2)},
        {"tools_trigger_intensity", picojson::value(0.567)},
        {"enable_tools_feedback", picojson::value("false")},
        {"test_extra_toggle", picojson::value(true)},
        {"unknown", picojson::value(true)},
    };
    const auto normalized = profiles::Normalize(extended, input);
    Require(normalized.at("language").get<std::string>() == "ru", "Language was not preserved");
    Require(normalized.at("impact_trigger_force").get<double>() == 8, "Upper clamp failed");
    Require(normalized.at("aquaglider_rumble").get<double>() == 0, "Lower clamp failed");
    Require(std::abs(normalized.at("tools_trigger_intensity").get<double>() - 0.57) < 1e-8, "Slider rounding failed");
    Require(normalized.at("enable_tools_feedback").get<bool>(), "Invalid toggle must use the schema default");
    Require(normalized.at("test_extra_toggle").get<bool>(), "New schema keys must round-trip automatically");
    Require(normalized.find("unknown") == normalized.end(), "Unknown keys must be ignored");

    const auto exportPath = profiles::fs::temp_directory_path() /
        (L"DualSense-профиль-" + std::to_wstring(GetCurrentProcessId()) + L".json");
    struct RemoveOnExit {
        profiles::fs::path file;
        ~RemoveOnExit() { DeleteFileW(file.c_str()); }
    } cleanup{exportPath};
    Require(profiles::WriteObject(exportPath, normalized), "Unicode export failed");
    Require(profiles::ReadObject(exportPath) == normalized, "Unicode round-trip failed");
    Require(!profiles::WriteObject(exportPath, defaults, false), "Default creation overwrote a profile");
    Require(profiles::ReadObject(exportPath) == normalized, "Profile changed after a failed write");
    std::ofstream(exportPath, std::ios::binary) << "{} not-json";
    Require(!profiles::ReadObject(exportPath), "Malformed profile was accepted");
}

} // namespace

int wmain(int argc, wchar_t** argv)
{
    try {
        Require(argc == 2, "Pass the mod directory");
        VerifyProfiles(argv[1]);
        std::cout << "Profile schema, presets, validation, and Unicode round-trip passed.\n";
        return 0;
    } catch (const std::exception& error) {
        std::cerr << error.what() << '\n';
        return 1;
    }
}
