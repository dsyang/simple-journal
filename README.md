# Simple Journal (KOReader → Notion)

A small KOReader plugin to write short, text-only daily journal entries on your
e-reader (Kindle, Kobo, etc.) and sync them to a Notion database.

Entries are saved to a **local queue first**, so journaling never depends on
having wifi. The queue is flushed to Notion automatically after you write (if
online) or on demand from the menu.

## Features

- **New entry** — full-screen on-screen keyboard, multi-line. Title defaults to the date/time.
- **Offline-first queue** — write anytime; entries push to Notion when a connection is available.
- **Sync now** — manually flush the queue and turn on wifi if needed.
- Each entry becomes a **new page (row)** in your Notion database, with the body as paragraph blocks.

## Notion setup (one time)

1. Create a Notion **integration** at <https://www.notion.so/my-integrations> and copy its
   *Internal Integration Secret* (this is your **token**, starts with `ntn_`/`secret_`).
2. Create a **database** in Notion for your journal. It just needs a title property
   (the default `Name` column is fine).
3. Open the database → **⋯ menu → Connections → Connect to** your integration, so it can write to it.
4. Get the **database ID**: open the database as a full page; the ID is the 32-char
   hex string in the URL — `notion.so/<workspace>/<DATABASE_ID>?v=...`.

## Configure in KOReader

**Tools (≡) → Journal → Settings**

- **Notion token** — paste the integration secret.
- **Database ID** — paste the 32-char ID.
- **Title property** — only change this if your database's title column isn't named `Name`.

### Optional: credentials from a file

Typing a long token on an e-ink keyboard is painful. Instead, copy
[`config.example.lua`](simplejournal.koplugin/config.example.lua) to
`simplejournal.koplugin/config.lua` and fill in your values:

```lua
return {
    token = "ntn_xxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxxx",
    database_id = "ab4800dbdbb44341b6f8f5c4240821f9",
}
```

Values in `config.lua` override the in-app Settings menu. The file is gitignored,
so your token stays out of version control. Leave a field out to fall back to the
menu value.

## Deploy to your device

A `.koplugin` folder is installed by copying it into KOReader's `plugins/` directory.

1. Connect the device over USB.
2. Copy the `simplejournal.koplugin/` folder into `koreader/plugins/` on the device.
   - Kindle (jailbroken): typically `/mnt/us/koreader/plugins/`
   - Kobo: `.adds/koreader/plugins/`
3. Restart KOReader. The plugin appears under **Tools (≡) → Journal**.

To iterate: edit the files on your PC, re-copy the folder, restart KOReader.

## Usage

- **Tools (≡) → Journal → New entry**, type, **Save**.
- Bind **New journal entry** to a gesture via **Gesture Manager** for one-tap access.

## Notes / limits

- Body text is split into paragraph blocks; Notion caps a single text run at 2000 chars
  (handled automatically), so very long entries still sync fine.
- If you get a TLS/connection error on older Kindle firmware, make sure KOReader itself can
  reach the internet (e.g. its OPDS/news features work) — the plugin uses KOReader's bundled
  `ssl.https`.
