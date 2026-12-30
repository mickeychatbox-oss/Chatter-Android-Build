# Chatter authentication email templates

These HTML templates are configured for local Supabase CLI use in `supabase/config.toml`.
They are **not automatically applied to the hosted Supabase project** by a GitHub commit.

## Required hosted-project setup

1. In Supabase Dashboard, open **Authentication → SMTP Settings**.
2. Confirm **Custom SMTP is enabled** and the provider credentials are valid. The default Supabase SMTP service only sends to project-organisation team addresses; it is not suitable for public Chatter signups.
3. Open **Authentication → Email Templates**.
4. Replace the **Confirm signup** body with the complete contents of `confirmation.html`.
5. Replace the **Magic link** body with the complete contents of `magic_link.html`.
6. Set the subjects to:
   - Confirm signup: `Your Chatter verification code`
   - Magic link: `Your Chatter sign-in code`
7. Ensure both templates contain `{{ .Token }}` and do not contain `{{ .ConfirmationURL }}`. Supabase chooses OTP versus magic-link behavior based on these variables. New/unconfirmed accounts use Confirm signup; confirmed accounts use Magic link.
8. Save, then test with one new Gmail address and inspect Auth Logs plus the recipient's Inbox/Spam folders.

For password recovery, open **Reset password**, replace its body with the complete contents of `recovery.html`, and set the subject to `Your Chatter password reset code`. This template must contain `{{ .Token }}` and must not contain `{{ .ConfirmationURL }}`. The app verifies this six-digit code using `OtpType.recovery`, then opens the new-password screen.

## Gmail SMTP note

If using Gmail SMTP, use the sender Gmail address as the SMTP username and a Google **App Password** (not the normal Gmail password). Keep the App Password only in Supabase's SMTP settings; never commit it or send it in chat. The remembered setup used `smtp.gmail.com` on port `465` (SSL). Verify those values in the dashboard rather than assuming the hosted project is using them.

Supabase docs:
- https://supabase.com/docs/guides/auth/auth-smtp
- https://supabase.com/docs/guides/auth/auth-email-templates
- https://supabase.com/docs/guides/auth/auth-email-passwordless
