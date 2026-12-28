-- Minimal UTF-8 safe JSON encoder/decoder for UE4SS Lua 5.4
local M = {}

local OBJECT_MT = { __json_object = true }
function M.object(t)
    return setmetatable(t or {}, OBJECT_MT)
end

local escape_map = {
    ['"'] = '\\"',
    ['\\'] = '\\\\',
    ['\b'] = '\\b',
    ['\f'] = '\\f',
    ['\n'] = '\\n',
    ['\r'] = '\\r',
    ['\t'] = '\\t',
}

local function encode_str(s)
    return '"' .. s:gsub('[%z\1-\31\\"]', function(c)
        return escape_map[c] or string.format("\\u%04x", c:byte())
    end) .. '"'
end

local function is_array(t)
    local count = 0
    local max_i = 0
    for k, _ in pairs(t) do
        if type(k) ~= "number" or k < 1 or math.floor(k) ~= k then
            return false, 0
        end
        if k > max_i then max_i = k end
        count = count + 1
    end
    return count == max_i, count
end

local function encode_val(v, indent, level)
    local tv = type(v)
    if v == nil then
        return "null"
    elseif tv == "boolean" then
        return v and "true" or "false"
    elseif tv == "number" then
        if v ~= v or v == math.huge or v == -math.huge then
            return "0"
        end
        if math.type and math.type(v) == "integer" then
            return tostring(v)
        end
        return string.format("%.10g", v)
    elseif tv == "string" then
        return encode_str(v)
    elseif tv == "table" then
        local mt = getmetatable(v)
        local forceObj = mt and mt.__json_object == true
        local arr, n = false, 0
        if not forceObj then
            arr, n = is_array(v)
        end
        if arr then
            if n == 0 then return "[]" end
            local parts = {}
            for i = 1, n do
                parts[i] = encode_val(v[i], indent, level + 1)
            end
            if indent then
                local nl = "\n" .. string.rep("  ", level + 1)
                local end_nl = "\n" .. string.rep("  ", level)
                return "[" .. nl .. table.concat(parts, "," .. nl) .. end_nl .. "]"
            end
            return "[" .. table.concat(parts, ",") .. "]"
        else
            local keys = {}
            for k in pairs(v) do
                keys[#keys + 1] = k
            end
            table.sort(keys, function(a, b) return tostring(a) < tostring(b) end)
            if #keys == 0 then return "{}" end
            local parts = {}
            for _, k in ipairs(keys) do
                local val = encode_val(v[k], indent, level + 1)
                local sep = indent and ": " or ":"
                parts[#parts + 1] = encode_str(tostring(k)) .. sep .. val
            end
            if indent then
                local nl = "\n" .. string.rep("  ", level + 1)
                local end_nl = "\n" .. string.rep("  ", level)
                return "{" .. nl .. table.concat(parts, "," .. nl) .. end_nl .. "}"
            end
            return "{" .. table.concat(parts, ",") .. "}"
        end
    end
    return "null"
end

function M.encode(v, pretty)
    return encode_val(v, pretty ~= false, 0)
end

-- Decoder
local function skip_ws(s, i)
    while true do
        local b = s:byte(i)
        if b == 32 or b == 9 or b == 10 or b == 13 then
            i = i + 1
        else
            return i
        end
    end
end

local parse_val

local function utf8_encode(cp)
    if cp < 0x80 then
        return string.char(cp)
    elseif cp < 0x800 then
        return string.char(0xC0 + math.floor(cp / 64), 0x80 + (cp % 64))
    elseif cp < 0x10000 then
        return string.char(
            0xE0 + math.floor(cp / 4096),
            0x80 + (math.floor(cp / 64) % 64),
            0x80 + (cp % 64)
        )
    else
        return string.char(
            0xF0 + math.floor(cp / 262144),
            0x80 + (math.floor(cp / 4096) % 64),
            0x80 + (math.floor(cp / 64) % 64),
            0x80 + (cp % 64)
        )
    end
end

local unesc = {
    ['"'] = '"', ['\\'] = '\\', ['/'] = '/',
    b = '\b', f = '\f', n = '\n', r = '\r', t = '\t',
}

local function parse_str(s, i)
    i = i + 1 -- skip opening quote
    local out = {}
    local start = i
    while i <= #s do
        local c = s:sub(i, i)
        if c == '"' then
            if i > start then out[#out + 1] = s:sub(start, i - 1) end
            return table.concat(out), i + 1
        elseif c == '\\' then
            if i > start then out[#out + 1] = s:sub(start, i - 1) end
            local nxt = s:sub(i + 1, i + 1)
            if nxt == 'u' then
                local hex = s:sub(i + 2, i + 5)
                local cp = tonumber(hex, 16) or 0x3F
                out[#out + 1] = utf8_encode(cp)
                i = i + 6
            else
                out[#out + 1] = unesc[nxt] or nxt
                i = i + 2
            end
            start = i
        else
            i = i + 1
        end
    end
    error("Unterminated JSON string")
end

local function parse_num(s, i)
    local j = i
    while j <= #s do
        local c = s:sub(j, j)
        if c:match("[%d%.eE%+%-]") then
            j = j + 1
        else
            break
        end
    end
    local n = tonumber(s:sub(i, j - 1))
    if not n then error("Invalid JSON number at " .. i) end
    return n, j
end

local function parse_arr(s, i)
    i = skip_ws(s, i + 1)
    local res = {}
    if s:sub(i, i) == "]" then return res, i + 1 end
    local idx = 1
    while true do
        local v
        v, i = parse_val(s, i)
        res[idx] = v
        idx = idx + 1
        i = skip_ws(s, i)
        local c = s:sub(i, i)
        if c == "]" then return res, i + 1 end
        if c ~= "," then error("Expected ',' or ']' at " .. i) end
        i = skip_ws(s, i + 1)
    end
end

local function parse_obj(s, i)
    i = skip_ws(s, i + 1)
    local res = {}
    if s:sub(i, i) == "}" then return res, i + 1 end
    while true do
        if s:sub(i, i) ~= '"' then error("Expected string key at " .. i) end
        local k
        k, i = parse_str(s, i)
        i = skip_ws(s, i)
        if s:sub(i, i) ~= ":" then error("Expected ':' at " .. i) end
        i = skip_ws(s, i + 1)
        local v
        v, i = parse_val(s, i)
        res[k] = v
        i = skip_ws(s, i)
        local c = s:sub(i, i)
        if c == "}" then return res, i + 1 end
        if c ~= "," then error("Expected ',' or '}' at " .. i) end
        i = skip_ws(s, i + 1)
    end
end

parse_val = function(s, i)
    i = skip_ws(s, i)
    local c = s:sub(i, i)
    if c == '"' then return parse_str(s, i)
    elseif c == "{" then return parse_obj(s, i)
    elseif c == "[" then return parse_arr(s, i)
    elseif c == "t" and s:sub(i, i + 3) == "true" then return true, i + 4
    elseif c == "f" and s:sub(i, i + 4) == "false" then return false, i + 5
    elseif c == "n" and s:sub(i, i + 3) == "null" then return nil, i + 4
    else return parse_num(s, i)
    end
end

function M.decode(s)
    if type(s) ~= "string" or s == "" then return nil end
    local ok, val = pcall(function()
        local v, _ = parse_val(s, 1)
        return v
    end)
    if ok then return val end
    return nil
end

function M.read_file(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local content = f:read("*a")
    f:close()
    return M.decode(content)
end

function M.write_file(path, tbl)
    local f = io.open(path, "w")
    if not f then return false end
    f:write(M.encode(tbl, true))
    f:close()
    return true
end

return M
