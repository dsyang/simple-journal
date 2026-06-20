--[[--
Journal: write short daily journal entries on your e-reader and sync them to a
Notion database.

Entries are always saved to a local queue first, so journaling never depends on
having wifi. The queue is flushed to Notion when a connection is available
(automatically after writing, or on demand from the menu).

This file is a humble shell: all decisions (validation, payload shape, queue
draining, menu/dialog state) live in the pure `journal_core` module so they can
be unit tested without KOReader. Here we only render those decisions into
widgets and perform I/O.
]]

local Dispatcher = require("dispatcher")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local NetworkMgr = require("ui/network/manager")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local LuaSettings = require("luasettings")
local DataStorage = require("datastorage")
local Core = require("journal_core")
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

-- This plugin's own directory, derived from the path of this source file, so we
-- can find a sibling config.lua regardless of where KOReader is installed.
local PLUGIN_DIR = debug.getinfo(1, "S").source:match("^@?(.*)[/\\]") or "."

-- Translated strings for the semantic message keys returned by journal_core.
local MESSAGES = {
    needs_config = _("Set your Notion token and database ID first (Journal > Settings)."),
}

-- Editable settings, rendered as the Settings submenu. "secret" values are
-- shown as set/not set rather than echoed back.
local SETTINGS_FIELDS = {
    { key = "token",          label = _("Notion token"),   prompt = _("Notion integration token"), secret = true },
    { key = "database_id",    label = _("Database ID"),    prompt = _("Notion database ID"),        secret = true },
    { key = "title_property", label = _("Title property"), prompt = _("Title property name"),       secret = false },
}

local function entryWord(n)
    return n == 1 and _("entry") or _("entries")
end

local SimpleJournal = WidgetContainer:extend{
    name = "simplejournal",
    is_doc_only = false,
}

----------------------------------------------------------------------
-- Settings
----------------------------------------------------------------------

function SimpleJournal:readSettings()
    local path = ("%s/simplejournal.lua"):format(DataStorage:getSettingsDir())
    self.settings = LuaSettings:open(path)
    self.queue = self.settings:readSetting("queue") or {}

    -- Base credentials come from the in-app Settings menu (LuaSettings); an
    -- optional config.lua in the plugin folder overrides them (handy to avoid
    -- typing a long token on the device). Title property defaults to "Name".
    local effective = Core.mergeConfig({
        token = self.settings:readSetting("token") or "",
        database_id = self.settings:readSetting("database_id") or "",
        title_property = self.settings:readSetting("title_property") or "Name",
    }, self:loadConfigFile())
    self.token = effective.token
    self.database_id = effective.database_id
    self.title_property = effective.title_property
end

-- Load the optional config.lua from the plugin root. Returns its table, or nil
-- if absent or invalid (a broken config never prevents the plugin from loading).
function SimpleJournal:loadConfigFile()
    local path = PLUGIN_DIR .. "/config.lua"
    local chunk, err = loadfile(path)
    if not chunk then
        -- loadfile returns nil + message both when the file is missing and when
        -- it has a syntax error; only the latter is worth warning about.
        if not err:match("No such file") and not err:match("cannot open") then
            logger.warn("SimpleJournal: ignoring invalid config.lua:", err)
        end
        return nil
    end
    local ok, cfg = pcall(chunk)
    if not ok or type(cfg) ~= "table" then
        logger.warn("SimpleJournal: config.lua did not return a table")
        return nil
    end
    return cfg
end

function SimpleJournal:saveQueue()
    self.settings:saveSetting("queue", self.queue)
    self.settings:flush()
end

function SimpleJournal:isConfigured()
    return Core.isConfigured(self.token, self.database_id)
end

----------------------------------------------------------------------
-- Lifecycle / menu
----------------------------------------------------------------------

function SimpleJournal:init()
    self:readSettings()
    self:onDispatcherRegisterActions()
    self.ui.menu:registerToMainMenu(self)
end

function SimpleJournal:onDispatcherRegisterActions()
    Dispatcher:registerAction("simplejournal_new_entry", {
        category = "none",
        event = "JournalNewEntry",
        title = _("New journal entry"),
        general = true,
    })
end

function SimpleJournal:onJournalNewEntry()
    self:newEntry()
    return true
end

function SimpleJournal:addToMainMenu(menu_items)
    menu_items.simplejournal = {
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
                    return Core.syncMenu(self:isConfigured(), #self.queue).enabled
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

function SimpleJournal:settingsMenu()
    local items = {}
    -- NB: don't name the loop index `_` here -- it would shadow the gettext `_`
    -- that the text_func closures below capture.
    for _idx, f in ipairs(SETTINGS_FIELDS) do
        items[#items + 1] = {
            text_func = function()
                local label = Core.settingLabel(f.secret, self[f.key])
                local shown = label.kind == "secret"
                    and (label.set and _("set") or _("not set"))
                    or label.value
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

function SimpleJournal:editSetting(key, title, touchmenu)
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

function SimpleJournal:newEntry()
    local view = Core.composeView(self:isConfigured())
    if view.kind == "message" then
        UIManager:show(InfoMessage:new{ text = MESSAGES[view.text] })
        return
    end

    local dialog
    dialog = InputDialog:new{
        title = view.title,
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
                    self:submitEntry(text)
                end,
            },
        }},
    }
    UIManager:show(dialog)
    dialog:onShowKeyboard()
end

function SimpleJournal:submitEntry(text)
    local entry = Core.makeEntry(text)
    if not entry then
        return -- nothing typed; silently discard
    end
    table.insert(self.queue, entry)
    self:saveQueue()

    -- Try to push right away; falls back to the queue if offline/error.
    NetworkMgr:runWhenOnline(function() self:flushQueue(false) end)
end

----------------------------------------------------------------------
-- Notion sync
----------------------------------------------------------------------

-- POST one entry to Notion. Returns true on success, or false + message.
function SimpleJournal:postEntry(entry)
    local body = rapidjson.encode(
        Core.buildPayload(self.database_id, self.title_property, entry))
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
    logger.warn("SimpleJournal: Notion POST failed", code, status, resp)
    return false, T(_("Notion error (%1)"), tostring(code or status or "no connection"))
end

-- Push as many queued entries as possible, oldest first.
function SimpleJournal:flushQueue(show_result)
    if #self.queue == 0 then
        if show_result then
            UIManager:show(InfoMessage:new{ text = _("Nothing to sync.") })
        end
        return
    end

    local result = Core.drainQueue(self.queue, function(entry)
        return self:postEntry(entry)
    end)
    self.queue = result.remaining
    self:saveQueue()

    if result.error then
        UIManager:show(InfoMessage:new{
            text = T(_("%1. %2 %3 still queued."),
                result.error, #self.queue, entryWord(#self.queue)),
        })
    elseif result.synced > 0 then
        UIManager:show(InfoMessage:new{
            text = T(_("Synced %1 %2 to Notion."), result.synced, entryWord(result.synced)),
        })
    end
end

return SimpleJournal
