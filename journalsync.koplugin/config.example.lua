-- Optional local credentials for the Journal plugin.
--
-- Copy this file to `config.lua` in the same folder and fill in your values.
-- `config.lua` is gitignored, so your Notion token stays out of version control.
--
-- Any value set here OVERRIDES the in-app Journal > Settings menu — handy for
-- avoiding typing a long token on the device's on-screen keyboard. Leave a
-- field out (or empty) to fall back to whatever you set in the menu.

return {
    token = "ntn_REPLACE_WITH_YOUR_INTEGRATION_TOKEN",
    database_id = "REPLACE_WITH_YOUR_DATABASE_ID",
    -- title_property = "Name",  -- only if your DB's title column isn't "Name"
}
