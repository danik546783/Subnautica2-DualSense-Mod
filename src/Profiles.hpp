#pragma once

#include "third_party/picojson.h"

#include <filesystem>
#include <optional>
#include <string>
#include <vector>

namespace profiles {

namespace fs = std::filesystem;
using Values = picojson::object;

struct Label {
    std::string en;
    std::string ru;
};

struct Parameter {
    std::string key;
    bool toggle;
    double min;
    double max;
    double step;
    picojson::value initial;
    Label label;
};

struct Preset {
    fs::path file;
    Label label;
};

struct Schema {
    std::vector<Parameter> parameters;
    std::vector<Preset> presets;
    std::map<std::string, Label> strings;
};

std::optional<Schema> ReadSchema(const fs::path& path);
std::optional<Values> ReadObject(const fs::path& path);
Values Normalize(const Schema& schema, const Values& input, const std::string& fallbackLanguage = "en");
bool WriteObject(const fs::path& path, const Values& values, bool replace = true);

} // namespace profiles
