# IRL 2.0 — private beta readiness (December 8, 2026)

## Current build
The preview branch contains the tested UI, whole-minute sessions (1–180), shared Circles, group hangouts, private-by-default memories, profile galleries, activity badges, and the activity landscape. The landscape is intentionally not a geographic map: it displays only broad manually chosen setting categories and completed activities. There is no GPS access, exact location or live tracking. Posts are opt-in, addressed to specific accepted friends, delayed at least one hour after completion, and expire from the API after 24 hours. Users can remove them immediately.

## Safety and operations
- Block/remove/report from the friend profile; manage blocks in Settings > Privacy & safety. Blocking removes friendship, prevents renewed requests, hides the peer's profile and restricts group roster visibility.
- Reports are restricted to authorized database operators. The report queue is in irl2_private.reports and irl2_private.account_reports, with review_status and reviewed_at. A moderator can set moderation_hidden on a memory to remove it from galleries and photo retrieval. Never expose these tables or database administrator credentials to the client. Reports are not automatically reviewed; establish an adult-led moderation process before inviting a broad audience.
- Require a trusted adult operator to review reports promptly, remove abusive content, respond to safety issues and maintain a support contact. Do not ask testers to provide sensitive photos or details. Establish a plan for handling objectionable content and safeguarding minors.
- Account deletion requests are queued in irl2_private.deletion_requests; the request immediately turns off existing sharing and clears map posts. An operator must process each verified request and remove the account and associated personal content; cancelling does not restore previous sharing. No automated irreversible account deletion is deployed.
- Review foreign keys, legacy tables, authentication session revocation, and backups before deletion processing. Never delete users based on a report alone.
- Expired map entries are hidden by the API; set up a scheduled cleanup/retention job before broad release.

## Privacy notice draft (review and publish before launch)
IRL uses account email/authentication, username/display name, profile information, accepted friendships, Circle membership, session duration and completion, XP, optional photos/captions and optional activity choices. Photos are re-encoded on the device; users should not share identifying or sensitive details. Shared session history is optional. Map updates are manually selected past activities, not device location. Private social records are held in Supabase and accessed by checked server functions. Authorized operators can review safety reports. Users may stop sharing, remove photos or badges, leave Circles, block peers and request account deletion. Appearance preferences are saved locally. The operator must specify contact details, retention and deletion timelines, infrastructure and applicable privacy obligations before publishing. This is a draft, not a verified legal policy.

## Verification
- Previous user-reported end-to-end beta: 32/32 passed before map/safety changes.
- New JavaScript parsed. Temporary database fixtures verified selected audience, delay, hidden friend timestamps, unrelated-account denial, block/unblock and deletion request. Test accounts rolled back.
- RLS enabled on private tables, no direct client SELECT grants. Anonymous trigger-function execution revoked. Existing authenticated SECURITY DEFINER functions and disabled leaked-password protection remain advisor findings; review before public launch. Intentional no-policy private tables deny direct client access.
- Re-test all previous functionality, login/logout/account switching, real Safari/iPhone UI, expired map update, blocked account/group behavior, private image access and report/deletion workflow.
- Review old API tables and all security-definer functions, enable suitable password safeguards, set up moderation/content filtering, privacy policy and support contact, verify account-deletion completion and data retention. Use a staging environment for future schema changes.

## Native/Apple release
The live main HTML remains unchanged; the shared Supabase backend was updated. Do not merge the preview until regression tests and the privacy/security review are complete. Native app blocking is intentionally not implemented. It requires the local Xcode project, appropriate Apple developer enrollment with a parent/guardian where required, Family Controls distribution entitlement and physical-device testing. Do not claim that web timers detect phone use or block apps. TestFlight, App Store metadata, App Privacy details, review credentials and App Store approval remain separate release steps.

References: https://developer.apple.com/app-store/review/guidelines/ ; https://developer.apple.com/go/?id=ar-ad-support ; https://developer.apple.com/app-store/app-privacy-details/ ; https://supabase.com/docs/guides/auth/password-security .
