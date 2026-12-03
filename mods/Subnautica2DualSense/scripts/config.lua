local function readText(path)
    local file = io.open(path, "rb")
    if not file then
        return nil
    end
    local limit = 256 * 1024
    local payload = file:read(limit + 1)
    file:close()
    if payload and #payload <= limit then
        return payload:gsub("^\239\187\191", "")
    end
end

local function parse(json, payload)
    if not payload or not payload:match("^%s*{") then
        return nil
    end
    local ok, value = pcall(json.decode, payload)
    if ok and type(value) == "table" then
        return value
    end
end

local function normalizedValue(entry, value)
    if type(value) ~= type(entry.default) then
        return entry.default
    end
    if entry.type == "toggle" then
        return value
    end
    if value ~= value or value == math.huge or value == -math.huge then
        return entry.default
    end
    local clamped = math.max(entry.min, math.min(entry.max, value))
    local ticks = math.floor((clamped - entry.min) / entry.step + 0.5)
    return math.max(entry.min, math.min(entry.max, entry.min + ticks * entry.step))
end

return function(scriptsDirectory)
    local json = assert(loadfile(scriptsDirectory .. "json.lua"))()
    local root = scriptsDirectory .. "../"
    local lastPayload
    local current
    return function(force)
        local payload = readText(root .. "config.json")
        if current and not force and lastPayload == payload then
            return nil
        end
        lastPayload = payload
        local schema = parse(json, readText(root .. "schema.json"))
        if not schema or type(schema.parameters) ~= "table" then
            return nil, "Could not read schema.json."
        end
        local raw = parse(json, payload)
        if payload and not raw and current then
            return nil, "Could not read config.json. Keeping the last applied profile."
        end
        raw = raw or {}
        local profile = {language = raw.language == "ru" and "ru" or "en"}
        for _, entry in ipairs(schema.parameters) do
            if entry.type == "toggle" or entry.type == "slider" then
                profile[entry.key] = normalizedValue(entry, raw[entry.key])
            end
        end
        current = profile
        return current
    end
end
