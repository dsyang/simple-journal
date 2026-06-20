-- Generate Notion page-create payloads from journal_core.buildPayload, so the
-- live contract test POSTs the *exact* structure the plugin would send.
-- Reads creds from config.lua (path via JOURNAL_CONFIG env, else the repo copy).
package.path = "simplejournal.koplugin/?.lua;" .. package.path
local Core = require("journal_core")
local json = require("dkjson")

local cfg_path = os.getenv("JOURNAL_CONFIG") or "simplejournal.koplugin/config.lua"
local config = assert(loadfile(cfg_path))()
assert(config.database_id and config.database_id ~= "", "database_id missing in config")
local db = config.database_id
local title_prop = config.title_property or "Name"

local stamp = os.date("%Y-%m-%d %H:%M")
local function emit(path, entry)
    local f = assert(io.open(path, "w"))
    f:write(json.encode(Core.buildPayload(db, title_prop, entry)))
    f:close()
end

emit("spec/contract/payload_simple.json", {
    title = stamp .. " contract-simple",
    body = "Hello from the KOReader Journal contract test.\nSecond paragraph line.",
})
emit("spec/contract/payload_long.json", {
    title = stamp .. " contract-long",
    body = string.rep("x", 1900) .. string.rep("y", 300), -- 2200 chars -> 2 blocks
})
print("payloads written")
