# WidgetNineHub — Cloudflare Worker Config Sync

Lekki, darmowy (plan Cloudflare Free, bez karty kredytowej) endpoint do synchronizacji ~1 KB JSON konfiguracji (aktywne moduły, wybrane 2 przystanki i aktywne linie) między główną aplikacją a widgetem na darmowym Apple ID.

## Deploy w 2 minuty

1. Załóż darmowe konto na https://dash.cloudflare.com/
2. W tym katalogu uruchom:
   ```bash
   cd Backend/config-worker
   npm install
   npx wrangler login
   npx wrangler kv namespace create CONFIG_KV
   ```
3. Skopiuj `wrangler.example.toml` jako `wrangler.toml` (ignorowany przez Git), skopiuj zwrócone `id` namespace'u KV i wklej je w miejsce `REPLACE_WITH_YOUR_KV_NAMESPACE_ID`.
4. Wygeneruj własny długi sekretny token (min. 16 znaków) i zapisz go jako secret Workera:
   ```bash
   openssl rand -hex 24
   npx wrangler secret put API_TOKEN
   ```
5. Wdróż Worker:
   ```bash
   npx wrangler deploy
   ```
6. Skopiuj zwrócony adres `https://widget-nine-hub-config.<twoja-subdomena>.workers.dev` oraz token do pliku `WidgetNineHub/Config.local.xcconfig` (lub bezpośrednio w ustawieniach synchronizacji w aplikacji).
