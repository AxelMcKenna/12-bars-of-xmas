# 12 Bars of Xmas for iPhone

Native SwiftUI app for iOS 17 or later. It uses Apple Maps, Core Location, PhotosPicker, Keychain and Apple Push Notification service. The approved red-and-white design uses bundled Instrument Sans and DM Sans.

## Open and sign

1. Open `ios/Xmas.xcodeproj` with Xcode 16 or newer. Select the shared **Xmas** scheme and an iPhone simulator.
2. The app is pointed at the dedicated **12 Bars of Xmas** Supabase project in **Rift**. Its Info.plist contains the project’s publishable key, which is intended for clients. Auth email still needs a working SMTP sender and numeric OTP template.
3. For an iPhone or TestFlight build, select your Apple Developer team under **Signing & Capabilities**. The provisional bundle ID is `nz.xmascrawl.ios`. Register it with the team or set your own in Xcode. Enable Push Notifications and the Location updates background mode for the App ID and provisioning profile.
4. Use a Debug provisioning profile for the APNs sandbox and Release for APNs production. Archive from Xcode and distribute through TestFlight when the physical-device checks below pass.

## Build from Terminal on the Mac

Run these from the extracted source folder:

```sh
./ios/build.sh simulator
./ios/build.sh device
```

The default output is `ios/.build/`. The simulator ZIP contains a simulator app bundle. The device ZIP is an unsigned device build for compilation verification. For the signed archive, set your Apple Developer team in Xcode first, then run:

```sh
./ios/build.sh archive
```

If you use a team override for a local build, run `XMAS_DEVELOPMENT_TEAM=YOUR_TEAM_ID ./ios/build.sh archive`. The resulting `.xcarchive` opens in Xcode Organizer for TestFlight distribution.

Native invitations use `xmascrawl://join?year=2026&invite=CODE`. The invitation also includes the code and year as plain text so recipients who don’t have the app yet can paste it after installing. The original 2026 first-organiser code works in the native join form. Typed numeric email codes are the primary sign-in path. If you enable native link sign-in, allowlist `xmascrawl://auth` in Supabase Auth and use a token-hash template such as `xmascrawl://auth?token_hash={{ .TokenHash }}&type=email`.

## Background location

- Share location is off until the participant opts in on this device and for this crawl. **Share while iPhone is locked** is a separate choice on the consent sheet. iOS permission requests appear after that choice.
- Native background location uses a visible iOS indicator while it is active. The device throttles fixes by time and movement and skips updates while disconnected. Coordinates are never queued or cached on disk.
- The backend independently checks active membership, the event window, consent and freshness for every fix. It stores only the latest point. It clears the point when the participant opts out, the event closes or the retention window expires. If someone opts out offline, the app stops immediately and queues only the disable flag. The other participants may see an aging pin until the flag syncs or the pin expires.
- Map pins show how long ago the fix arrived. Older pins are marked as stale and disappear after 15 minutes. The Lost Santa notice indicates an aging pin. It is not an emergency alert.

## V2 features

- Community includes private venue-linked photos, a chat, reactions, Best Santa voting, and organiser moderation.
- Awards publish after the event. Categories are Best Santa, Route Champion and Water Champion. Drink totals remain optional and never determine awards. There is no first-to-bail category.
- History keeps an annual recap, personal bars/water/drink stats, past photos, Hall of Fame, and organiser-managed tradition and tribute text. Previous event membership is required. An organiser can create the next year’s draft from iPhone. Crawlers use the same accounts and join each new event with a fresh invitation.
- Profile has System, Light and Dark appearance options and a high-contrast control setting.
- Opt-in push notifications cover announcements and a reminder ten minutes before a planned next stop. Notifications carry generic text. Event data stays inside the app.

## Activate push delivery

The `xmas-push` Edge Function and private outbox are deployed. Delivery needs an Apple APNs authentication key and a scheduled worker call.

1. Add Supabase Edge Function secrets `APNS_PRIVATE_KEY` (the Apple .p8 key), `APNS_KEY_ID`, `APNS_TEAM_ID`, `APNS_BUNDLE_ID` (match the signed Xcode bundle ID), and `XMAS_PUSH_SECRET` (at least 32 random characters). Keep these server-side.
2. In the same project, enable the **pg_net** extension and store the dispatch secret in **Vault** as `xmas_push_dispatch`. Schedule the outbox delivery with Supabase Cron. This example uses the dedicated Rift project's function URL and the matching Vault value.

```sql
select cron.schedule(
  'xmas-push-dispatch',
  '* * * * *',
  $job$
    select net.http_post(
      url := 'https://omwlyeyjwvphddhktmif.supabase.co/functions/v1/xmas-push',
      headers := jsonb_build_object('x-xmas-dispatch', decrypted_secret),
      body := '{}'::jsonb
    )
    from vault.decrypted_secrets
    where name = 'xmas_push_dispatch';
  $job$
);
```

3. Sign a Debug build onto an iPhone, enable notifications, publish a test announcement and tap **Send push** in organiser tools. Repeat using the TestFlight build to verify the production APNs environment.

## Verification

- `ios/Tests/run-db.sh` provisions disposable local PostgreSQL and exercises v2 member access, private photos, chat, reactions, awards, archive, next-year accounts, push leasing, and the location lifecycle.
- Swift sources can be parsed on Linux with Swift 6.2. Models, the network client, and the offline data reducer can be compiled and exercised there. SwiftUI, MapKit, Push Notifications and Core Location require Xcode and a real iPhone for full verification.
- Test real email delivery, app restart, reception loss and reconnect, background sharing with the screen locked, permission changes in iPhone Settings, location opt-out and expiry, and APNs receipt before inviting the group. iOS or the user can stop location services, including after force-quitting the app.
