# ProEdit AI server

A small Cloudflare Worker that plans auto edits for the ProEdit app. It holds **your** Gemini key,
so your users don't need a key. The phone sends its own analysis of the clips plus about 24 small
frames, and the Worker asks Gemini Flash for the edit plan (JSON) and sends it back.

- Each phone gets `FREE_DAILY_LIMIT` auto edits per day (10 by default), each network address
  `IP_DAILY_LIMIT`, and all users together `GLOBAL_DAILY_LIMIT`, which caps your Gemini bill.
- The editor's instructions are in `src/prompt.ts`. Edit them and deploy again to improve every
  user's edits without an app update.
- Claude is already wired in as a later "Pro" option (`PRO_ENABLED`). Keep it `false` until the
  server checks App Store purchases, otherwise anyone could ask for Pro.

## Set up (about 10 minutes, once)

You need:
1. A free **Cloudflare** account: https://dash.cloudflare.com/sign-up
2. A **Gemini API key** from Google AI Studio: https://aistudio.google.com/apikey
   (turn on billing in Google Cloud for higher limits; the free tier is fine for testing).
3. **Node.js 20 or newer**: https://nodejs.org

Then in this folder (`server/proedit-ai`):

```
npm install
npx wrangler login
npx wrangler kv namespace create LIMITS
```

Copy the `id` it prints into `wrangler.toml` (replace `PASTE-YOUR-KV-ID-HERE`). Then:

```
npx wrangler secret put GEMINI_API_KEY
npx wrangler secret put APP_KEY
npm run deploy
```

For `APP_KEY`, type any long random text (for example 32 letters and numbers). The deploy prints
your address, like `https://proedit-ai.yourname.workers.dev`.

## Connect the app

In `ProEdit/Info.plist` set:
- `ProEditAIURL` to the address from the deploy
- `ProEditAIAppKey` to the same text you used for `APP_KEY`

Build the app. Me > AI Assistant now says "Auto edit with ProEdit AI".

## Check it works

Open the address in a browser: it should show `{"ok":true,"service":"proedit-ai"}`.
To watch requests live: `npx wrangler tail`.

## Cost

Gemini Flash costs well under 1 cent per auto edit (about 24 small pictures plus text).
Cloudflare Workers and KV are free up to 100,000 requests a day.
