--[[--
Layer-1 unit tests for journal_core (pure logic, no KOReader).

Run from the repo root in WSL/Linux:
    luarocks install busted     # one time
    busted spec/journal_core_spec.lua
]]

package.path = "simplejournal.koplugin/?.lua;" .. package.path
local Core = require("journal_core")

-- A fixed timestamp so date-based assertions are deterministic:
-- 2026-06-19 12:00:00 local time is not guaranteed, so build from a known
-- UTC date and assert against the same os.date call.
local FIXED = os.time({ year = 2026, month = 6, day = 19, hour = 12, min = 0, sec = 0 })
local FIXED_DATE = os.date("%Y-%m-%d", FIXED)

describe("Core.isConfigured", function()
    it("requires both token and database id", function()
        assert.is_true(Core.isConfigured("tok", "db"))
        assert.is_false(Core.isConfigured("", "db"))
        assert.is_false(Core.isConfigured("tok", ""))
        assert.is_false(Core.isConfigured(nil, nil))
    end)
end)

describe("Core.mergeConfig", function()
    local base = { token = "base_tok", database_id = "base_db", title_property = "Name" }

    it("keeps base values when there is no override file", function()
        assert.are.same(base, Core.mergeConfig(base, nil))
    end)

    it("lets the file override individual fields", function()
        local r = Core.mergeConfig(base, { token = "file_tok" })
        assert.equals("file_tok", r.token)
        assert.equals("base_db", r.database_id)   -- untouched
        assert.equals("Name", r.title_property)
    end)

    it("treats empty strings in the file as 'not set'", function()
        local r = Core.mergeConfig(base, { token = "", database_id = "file_db" })
        assert.equals("base_tok", r.token)        -- empty override ignored
        assert.equals("file_db", r.database_id)
    end)
end)

describe("Core.chunkText", function()
    it("returns a single empty chunk for empty input", function()
        assert.are.same({ "" }, Core.chunkText(""))
    end)

    it("returns one chunk for short input", function()
        assert.are.same({ "hello" }, Core.chunkText("hello"))
    end)

    it("keeps exactly MAX_TEXT_LEN in one chunk", function()
        local s = string.rep("a", Core.MAX_TEXT_LEN)
        local parts = Core.chunkText(s)
        assert.equals(1, #parts)
        assert.equals(Core.MAX_TEXT_LEN, #parts[1])
    end)

    it("splits one byte over the limit into two chunks, losslessly", function()
        local s = string.rep("a", Core.MAX_TEXT_LEN + 1)
        local parts = Core.chunkText(s)
        assert.equals(2, #parts)
        assert.equals(Core.MAX_TEXT_LEN, #parts[1])
        assert.equals(1, #parts[2])
        assert.equals(s, table.concat(parts))
    end)

    it("splits a long body into the expected number of chunks, losslessly", function()
        local s = string.rep("x", Core.MAX_TEXT_LEN * 2 + 200)
        local parts = Core.chunkText(s)
        assert.equals(3, #parts)
        assert.equals(s, table.concat(parts))
    end)

    -- KNOWN LIMITATION: chunkText slices by byte, not UTF-8 codepoint. With
    -- multibyte text the cut can land mid-character, and the cap counts bytes
    -- rather than Notion's 2000-character limit. This test documents current
    -- behavior so the decision to fix (util.splitToChars) is explicit.
    it("currently splits on bytes, which can break a multibyte char", function()
        -- "a" + 950x "é" (each é = 2 bytes) = 1901 bytes; the 1900-byte cut
        -- lands on the lead byte (0xC3) of the final é.
        local s = "a" .. string.rep("\195\169", 950)
        local parts = Core.chunkText(s)
        assert.equals(2, #parts)
        assert.equals(Core.MAX_TEXT_LEN, #parts[1])
        assert.equals(0xC3, parts[1]:byte(Core.MAX_TEXT_LEN)) -- incomplete UTF-8 tail
        assert.equals(s, table.concat(parts))                 -- still lossless
    end)
end)

describe("Core.buildPayload", function()
    local entry = { title = "2026-06-19", body = "hello world" }

    it("sets the database parent", function()
        local p = Core.buildPayload("db123", "Name", entry)
        assert.are.same({ database_id = "db123" }, p.parent)
    end)

    it("keys the title under the configured property", function()
        local p = Core.buildPayload("db", "Journal Date", entry)
        assert.equals("2026-06-19",
            p.properties["Journal Date"].title[1].text.content)
        assert.is_nil(p.properties["Name"])
    end)

    it("produces one paragraph block per chunk", function()
        local long = { title = "t", body = string.rep("z", Core.MAX_TEXT_LEN + 5) }
        local p = Core.buildPayload("db", "Name", long)
        assert.equals(2, #p.children)
        for _, block in ipairs(p.children) do
            assert.equals("block", block.object)
            assert.equals("paragraph", block.type)
        end
        assert.equals("z", p.children[2].paragraph.rich_text[1].text.content:sub(1, 1))
    end)

    it("matches the full expected structure for a simple entry", function()
        assert.are.same({
            parent = { database_id = "db" },
            properties = {
                Name = { title = { { text = { content = "2026-06-19" } } } },
            },
            children = {
                {
                    object = "block",
                    type = "paragraph",
                    paragraph = {
                        rich_text = { { type = "text", text = { content = "hello world" } } },
                    },
                },
            },
        }, Core.buildPayload("db", "Name", entry))
    end)
end)

describe("Core.makeEntry", function()
    it("discards nil / empty / whitespace-only text", function()
        assert.is_nil(Core.makeEntry(nil))
        assert.is_nil(Core.makeEntry(""))
        assert.is_nil(Core.makeEntry("   \n\t  "))
    end)

    it("builds a dated record from real text", function()
        local e = Core.makeEntry("today I read a book", FIXED)
        assert.equals(FIXED_DATE, e.title)
        assert.equals("today I read a book", e.body)
    end)

    it("preserves multi-line bodies verbatim", function()
        local e = Core.makeEntry("line one\nline two", FIXED)
        assert.equals("line one\nline two", e.body)
    end)
end)

describe("Core.composeView", function()
    it("returns a needs_config message when unconfigured", function()
        assert.are.same({ kind = "message", text = "needs_config" },
            Core.composeView(false))
    end)

    it("returns a dated compose view when configured", function()
        assert.are.same({ kind = "compose", title = FIXED_DATE },
            Core.composeView(true, FIXED))
    end)
end)

describe("Core.syncMenu", function()
    it("is enabled only when configured and the queue is non-empty", function()
        assert.is_true(Core.syncMenu(true, 3).enabled)
        assert.is_false(Core.syncMenu(true, 0).enabled)
        assert.is_false(Core.syncMenu(false, 3).enabled)
    end)

    it("reports the queue count", function()
        assert.equals(5, Core.syncMenu(true, 5).count)
    end)
end)

describe("Core.settingLabel", function()
    it("hides secret values behind set/not-set", function()
        assert.are.same({ kind = "secret", set = true }, Core.settingLabel(true, "ntn_x"))
        assert.are.same({ kind = "secret", set = false }, Core.settingLabel(true, ""))
    end)

    it("echoes plain values", function()
        assert.are.same({ kind = "plain", value = "Name" }, Core.settingLabel(false, "Name"))
    end)
end)

describe("Core.drainQueue", function()
    local function always_ok() return true end

    it("syncs the whole queue when every post succeeds", function()
        local r = Core.drainQueue({ "a", "b", "c" }, always_ok)
        assert.equals(3, r.synced)
        assert.are.same({}, r.remaining)
        assert.is_nil(r.error)
    end)

    it("stops at the first failure and keeps order of the remainder", function()
        local seen = {}
        local r = Core.drainQueue({ "a", "b", "c", "d" }, function(e)
            seen[#seen + 1] = e
            if e == "b" then return false, "boom" end
            return true
        end)
        assert.equals(1, r.synced)               -- only "a" went through
        assert.equals("boom", r.error)
        assert.are.same({ "b", "c", "d" }, r.remaining)
        assert.are.same({ "a", "b" }, seen)      -- "c"/"d" never attempted
    end)

    it("does an empty drain cleanly", function()
        local r = Core.drainQueue({}, always_ok)
        assert.equals(0, r.synced)
        assert.are.same({}, r.remaining)
        assert.is_nil(r.error)
    end)

    it("treats a message-less failure as truthy error and stops", function()
        local r = Core.drainQueue({ "a", "b" }, function() return false end)
        assert.equals(0, r.synced)
        assert.is_truthy(r.error)
        assert.are.same({ "a", "b" }, r.remaining)
    end)
end)
