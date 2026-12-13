const contact = "colestockler@gmail.com"
const support = `12 Bars of Xmas — Support

Email ${contact} for help with invitations, sign-in, privacy, or abusive content. Include the crawl year and a description. Keep sign-in codes and passwords private.

New participants need an invitation from their organiser. Enter the invitation and your email, request a sign-in email, then enter its code or copy and paste its original sign-in link in the app. Existing participants can use their registered email.

Use the post menu in Community to report a post or block its author. Organisers can remove a post or ban a participant. Contact support about unresolved or urgent reports.

Location sharing is optional. Turn it off in the app or revoke location permission in iPhone Settings. The crawl map is not an emergency service.`

const privacy = `12 Bars of Xmas — Privacy policy
13 December 2026

We use your email address and an account identifier to sign you in. Your display name and optional avatar identify you to other crawl members. The app uses Supabase to host accounts, event records and private media.

When you choose to upload a photo or avatar, we send the image to OpenAI for automated safety screening before it is shared.

Members of your event can see your check-ins, chat messages, posted photos and reactions. Organisers manage invitations, membership, reports and event content. Drink and water entries are associated with your account. Sharing your drink total is optional. Event records, posts, awards and annual recaps can remain available after a crawl.

Location sharing is off until you choose to share. You can separately allow updates while your iPhone is locked. During the sharing window, active members of the event can see your latest position and its age. Pins disappear from the map after 15 minutes. Stopping sharing ends updates on this device immediately. If offline, the server receives the stop request on reconnection. The app does not keep a route history.

If you enable push notifications, the app can register an Apple device token with the service. Authentication, optional notifications and event features use data for app functionality. The app does not sell personal information or track you for targeted advertising.

You can remove your posts in Community and delete your account from Profile or the signed-in join screen. Account deletion removes your account, profile, memberships, uploaded photos, posts and personal event activity. Other people may have saved content outside the app.

Contact ${contact} for privacy questions, corrections, deletion help or abuse reports.`

Deno.serve(req => {
  const path = new URL(req.url).pathname.split("/").at(-1)
  const page = path === "privacy" ? privacy : path === "support" ? support : null
  return new Response(page, {status: page ? 200 : 404, headers: {"content-type":"text/plain; charset=utf-8"}})
})
