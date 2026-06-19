--[[--
Journal: write short daily journal entries on your e-reader and sync them to a
Notion database.

Entries are always saved to a local queue first, so journaling never depends on
having wifi. The queue is flushed to Notion when a connection is available
(automatically after writing, or on demand from the menu).
]]

local Dispatcher = require("dispatcher")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local LuaSettings = require("luasettings")
local DataStorage = require("datastorage")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template

-- Networking / JSON (all bundled with KOReader)
local https = require("ssl.https")
local ltn12 = require("ltn12")
local socketutil = require("socketutil")
local rapidjson = require("rapidjson")

local NOTION_VERSION = "2022-06-28"
local NOTION_API = "https://api.notion.com/v1/pages"
local MAX_TEXT_LEN = 1900 -- Notion caps a single rich_text content at 2000 chars

-- Editable settings, rendered as the Settings submenu. "secret" values are
-- shown as set/not set rather than echoed back.
local SETTINGS_FIELDS = {
    { key = "token",          label = _("Notion token"),   prompt = _("Notion integration token"), secret = true },
    { key = "database_id",    label = _("Database ID"),    prompt = _("Notion database ID"),        secret = true },
    { key = "title_property", label = _("Title property"), prompt = _("Title property name"),       secret = false },
}

local JournalSync = WidgetContainer:extend{
    name = "journalsync",
    is_doc_only = false,
}

----------------------------------------------------------------------
-- Settings
----------------------------------------------------------------------

function JournalSync:readSettings()
    local path = ("%s/journalsync.lua"):format(DataStorage:getSettingsDir())
    self.settings = LuaSettings:open(path)
    self.token = self.settings:readSetting("token") or ""
    self.database_id = self.settings:readSetting("database_id") or ""
    -- Name of the Notion title property (default for a new database is "Name").
    self.title_property = self.settings:readSetting("title_property") or "Name"
    self.queue = self.settings:readSetting("queue") or {}
end

function JournalSync:saveQueue()
    self.settings:saveSetting("queue", self.queue)
    self.settings:flush()
end

function JournalSync:isConfigured()
    return self.token ~= "" and self.database_id ~= ""
end

----------------------------------------------------------------------
-- Lifecycle / menu
----------------------------------------------------------------------

function JournalSync:init()
    self:readSettings()
    self:onDispatcherRegisterActions()
    self.ui.menu:registerToMainMenu(self)
end

function JournalSync:onDispatcherRegisterActions()
    Dispatcher:registerAction("journalsync_new_entry", {
        category = "none",
        event = "JournalNewEntry",
        title = _("New journal entry"),
        general = true,
    })
end

function JournalSync:onJournalNewEntry()
    self:newEntry()
    return true
end

function JournalSync:addToMainMenu(menu_items)
    menu_items.journalsync = {
        text = _("Journal"),
        sorting_hint = "tools",
        sub_item_table = {
            {
                text = _("New entry"),
                callback = function() self:newEntry() end,
            },
            {
                text_func = function()
                    return T(_("Sync now (%1 queued)"), #self.queue)
                end,
                enabled_func = function()
                    return self:isConfigured() and #self.queue > 0
                end,
                callback = function()
                    NetworkMgr:runWhenOnline(function() self:flushQueue(true) end)
                end,
            },
            {
                text = _("Settings"),
                sub_item_table = self:settingsMenu(),
            },
        },
    }
end

----------------------------------------------------------------------
-- Settings editor
----------------------------------------------------------------------

function JournalSync:settingsMenu()
    local items = {}
    for _, f in ipairs(SETTINGS_FIELDS) do
        items[#items + 1] = {
            text_func = function()
                local shown = f.secret
                    and (self[f.key] ~= "" and _("set") or _("not set"))
                    or self[f.key]
                return T(_("%1: %2"), f.label, shown)
            end,
            keep_menu_open = true,
            callback = function(touchmenu)
                self:editSetting(f.key, f.prompt, touchmenu)
            end,
        }
    end
    return items
end

function JournalSync:editSetting(key, title, touchmenu)
    local dialog
    dialog = InputDialog:new{
        title = title,
        input = self[key] or "",
        buttons = {{
            {
                text = _("Cancel"),
                id = "close",
                callback = function() UIManager:close(dialog) end,
            },
            {
                text = _("Save"),
                is_enter_default = true,
                callback = function()
                    local value = dialog:getInputText()
                    self[key] = value
                    self.settings:saveSetting(key, value)
                    self.settings:flush()
                    UIManager:close(dialog)
                    if touchmenu then touchmenu:updateItems() end
                end,
            },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

----------------------------------------------------------------------
-- Composing an entry
----------------------------------------------------------------------

function JournalSync:newEntry()
    if not self:isConfigured() then
        UIManager:show(InfoMessage:new{
            text = _("Set your Notion token and database ID first (Journal > Settings)."),
        })
        return
    end

    local dialog
    dialog = InputDialog:new{
        title = os.date("%Y-%m-%d"),
        input = "",
        allow_newline = true,
        fullscreen = true,
        condensed = true,
        buttons = {{
            {
                text = _("Cancel"),
                id = "close",
                callback = function() UIManager:close(dialog) end,
            },
            {
                text = _("Save"),
                is_enter_default = false,
                callback = function()
                    local text = dialog:getInputText()
                    UIManager:close(dialog)
                    self:saveEntry(text)
                end,
            },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function JournalSync:saveEntry(text)
    if not text or text:gsub("%s", "") == "" then
        return -- nothing typed; silently discard
    end
    local entry = {
        title = os.date("%Y-%m-%d"),
        body = text,
    }
    table.insert(self.queue, entry)
    self:saveQueue()

    -- Try to push right away; falls back to the queue if offline/error.
    NetworkMgr:runWhenOnline(function() self:flushQueue(false) end)
end

----------------------------------------------------------------------
-- Notion sync
----------------------------------------------------------------------

local function entryWord(n)
    return n == 1 and _("entry") or _("entries")
end

-- Split a long string into <= MAX_TEXT_LEN chunks (Notion's per-text limit).
local function chunkText(s)
    local parts = {}
    local i = 1
    while i <= #s do
        table.insert(parts, s:sub(i, i + MAX_TEXT_LEN - 1))
        i = i + MAX_TEXT_LEN
    end
    if #parts == 0 then parts = { "" } end
    return parts
end

function JournalSync:buildPayload(entry)
    local children = {}
    for _, part in ipairs(chunkText(entry.body)) do
        table.insert(children, {
            object = "block",
            type = "paragraph",
            paragraph = {
                rich_text = { { type = "text", text = { content = part } } },
            },
        })
    end
    local properties = {}
    properties[self.title_property] = {
        title = { { text = { content = entry.title } } },
    }
    return {
        parent = { database_id = self.database_id },
        properties = properties,
        children = children,
    }
end

-- POST one entry to Notion. Returns true on success, or false + message.
function JournalSync:postEntry(entry)
    local body = rapidjson.encode(self:buildPayload(entry))
    local sink = {}
    socketutil:set_timeout(10, 30)
    local ok, code, _headers, status = https.request{
        url = NOTION_API,
        method = "POST",
        headers = {
            ["Authorization"] = "Bearer " .. self.token,
            ["Notion-Version"] = NOTION_VERSION,
            ["Content-Type"] = "application/json",
            ["Content-Length"] = tostring(#body),
        },
        source = ltn12.source.string(body),
        sink = ltn12.sink.table(sink),
    }
    socketutil:reset_timeout()

    if ok and code == 200 then
        return true
    end
    local resp = table.concat(sink)
    logger.warn("JournalSync: Notion POST failed", code, status, resp)
    return false, T(_("Notion error (%1)"), tostring(code or status or "no connection"))
end

-- Push as many queued entries as possible, oldest first.
function JournalSync:flushQueue(show_result)
    if #self.queue == 0 then
        if show_result then
            UIManager:show(InfoMessage:new{ text = _("Nothing to sync.") })
        end
        return
    end

    local synced, last_err = 0, nil
    while #self.queue > 0 do
        local ok, err = self:postEntry(self.queue[1])
        if ok then
            table.remove(self.queue, 1)
            synced = synced + 1
        else
            last_err = err
            break -- stop on first failure; keep the rest queued
        end
    end
    self:saveQueue()

    if last_err then
        UIManager:show(InfoMessage:new{
            text = T(_("%1. %2 %3 still queued."),
                last_err, #self.queue, entryWord(#self.queue)),
        })
    elseif synced > 0 then
        UIManager:show(InfoMessage:new{
            text = T(_("Synced %1 %2 to Notion."), synced, entryWord(synced)),
        })
    end
end

return JournalSync
