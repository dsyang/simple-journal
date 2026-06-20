--[[--
Pure logic for the Journal plugin: Notion payload construction, entry
validation, the sync-queue reducer, and view-model decisions for the UI.

This module has **no KOReader dependencies** (only Lua stdlib), so it can be
unit tested with a bare Lua/busted process. `main.lua` is a humble shell that
renders these decisions into KOReader widgets and performs the actual I/O.

View-model functions return plain semantic data (keys, flags, counts) rather
than translated strings, so tests need no gettext and presentation stays in the
view layer.
]]

local Core = {}

Core.MAX_TEXT_LEN = 1900 -- Notion caps a single rich_text content at 2000 chars

local function dateTitle(now)
    return os.date("%Y-%m-%d", now)
end

-- token + database id are both required before we can sync.
function Core.isConfigured(token, database_id)
    return (token or "") ~= "" and (database_id or "") ~= ""
end

-- Prefer a non-empty override value, else fall back to the base value.
local function pick(override, base)
    if override ~= nil and override ~= "" then return override end
    return base
end

-- Merge credentials from an optional config file (override) over the values
-- read from LuaSettings (base). The file wins for any field it sets; empty
-- strings in the file are treated as "not set".
function Core.mergeConfig(base, override)
    override = override or {}
    return {
        token = pick(override.token, base.token),
        database_id = pick(override.database_id, base.database_id),
        title_property = pick(override.title_property, base.title_property),
    }
end

-- Split a string into <= MAX_TEXT_LEN byte chunks (Notion's per-text limit).
-- NOTE: this slices by byte, not UTF-8 codepoint (see journal_core_spec).
function Core.chunkText(s)
    local parts = {}
    local i = 1
    while i <= #s do
        parts[#parts + 1] = s:sub(i, i + Core.MAX_TEXT_LEN - 1)
        i = i + Core.MAX_TEXT_LEN
    end
    if #parts == 0 then parts = { "" } end
    return parts
end

-- Build the JSON-encodable table for POST /v1/pages.
function Core.buildPayload(database_id, title_property, entry)
    local children = {}
    for _, part in ipairs(Core.chunkText(entry.body)) do
        children[#children + 1] = {
            object = "block",
            type = "paragraph",
            paragraph = {
                rich_text = { { type = "text", text = { content = part } } },
            },
        }
    end
    local properties = {}
    properties[title_property] = {
        title = { { text = { content = entry.title } } },
    }
    return {
        parent = { database_id = database_id },
        properties = properties,
        children = children,
    }
end

-- Validate typed text into a queue entry, or nil to discard (blank/whitespace).
function Core.makeEntry(text, now)
    if not text or text:gsub("%s", "") == "" then
        return nil
    end
    return { title = dateTitle(now), body = text }
end

-- Decide whether the compose dialog can open.
function Core.composeView(configured, now)
    if not configured then
        return { kind = "message", text = "needs_config" }
    end
    return { kind = "compose", title = dateTitle(now) }
end

-- View-model for the "Sync now" menu item.
function Core.syncMenu(configured, count)
    return { count = count, enabled = configured and count > 0 }
end

-- View-model for a settings menu item's value display.
function Core.settingLabel(secret, value)
    if secret then
        return { kind = "secret", set = (value or "") ~= "" }
    end
    return { kind = "plain", value = value }
end

-- Drain the queue oldest-first, stopping at the first failure.
-- postFn(entry) -> ok, err. Returns { synced, remaining, error }.
function Core.drainQueue(queue, postFn)
    local synced, err, remaining = 0, nil, {}
    for _, entry in ipairs(queue) do
        if err then
            remaining[#remaining + 1] = entry
        else
            local ok, why = postFn(entry)
            if ok then
                synced = synced + 1
            else
                err = why or true -- ensure truthy so we stop on a message-less failure
                remaining[#remaining + 1] = entry
            end
        end
    end
    return { synced = synced, remaining = remaining, error = err }
end

return Core
