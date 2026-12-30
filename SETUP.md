# Setup guide

These are the only things you need to do by hand. **Steps 1 and 2 give you the complete app.** Step 3 adds Gemini. Steps 4 to 6 are only for publishing.

## 1. Install the tools

- Flutter **3.47 or newer** (built against 3.50.4): https://docs.flutter.dev/get-started
- Android: Android Studio, then run `flutter doctor --android-licenses`
- iPhone: a Mac with Xcode

Check with `flutter doctor`.

## 2. Run the app (no key needed)

```
cd spendwise_ai
flutter pub get
flutter test
flutter run
```

The assistant already works at this point, using built-in rules on the phone.

## 3. Turn on Gemini (optional)

1. Create a free key at https://aistudio.google.com/apikey
2. Give it to the app in **one** of these places:
| Where | Best for |
|---|---|
| In the app: **Settings > AI assistant > Google Gemini**, paste, **Save key** | Your own phone. Kept in the phone's secure storage |
| `env.json` in the project root | Development |

For `env.json`: copy `env.example.json` to `env.json`, fill in `GEMINI_API_KEY`, then run:

```
flutter run --dart-define-from-file=env.json
```

`env.json` is git-ignored, and a key placed there is ignored in release builds, because anyone could extract it from the app file.

3. In the app, choose **Google Gemini**, accept the privacy notice, and tap **Test connection**.

On Gemini's free tier, Google uses submitted content to improve its products. Read their terms before offering this to other people. Models and free limits change; check https://ai.google.dev/gemini-api/docs/pricing. Change the model with `GEMINI_MODEL` or in Settings. If you use the proxy, add the model to `ALLOWED_MODELS` too.

## 4. Publishing with AI for everyone: deploy the proxy

Skip this if users will add their own key, or if you publish without Gemini. You need a free Cloudflare account and Node.js.

```
cd backend_proxy
npm install
npx wrangler login
npx wrangler secret put GEMINI_API_KEY     # paste your Gemini key
npx wrangler secret put APP_TOKEN          # any long random string
npx wrangler deploy
```

Put the printed address in `AI_PROXY_URL` and the same random string in `AI_PROXY_TOKEN` in `env.json`. Leave `GEMINI_API_KEY` empty. The proxy limits each network address to 20 requests a minute. Also set a spending cap in Google's console.

## 5. Android release

1. Change `applicationId` in `android/app/build.gradle.kts` to an ID you own. It can't change after publishing.
2. Create a signing key, and keep a safe copy. Without it you can't update the app:
   ```
   keytool -genkey -v -keystore android/upload.jks -keyalg RSA -keysize 2048 -validity 10000 -alias upload
   ```
3. Create `android/key.properties`:
   ```
   storeFile=upload.jks
   storePassword=...
   keyAlias=upload
   keyPassword=...
   ```
4. Build:
   ```
   flutter build appbundle --dart-define-from-file=env.json
   ```

Google Play also needs a developer account, a privacy policy and the Data safety form. If Gemini is available in your app, declare that financial information is shared with Google.

## 6. iPhone release

Open `ios/Runner.xcworkspace` in Xcode, choose your team and a bundle ID you own under **Signing & Capabilities**, then run `flutter build ipa --dart-define-from-file=env.json`. An Apple Developer membership is required.
