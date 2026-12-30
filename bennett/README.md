# Bennett Legal layer

This fork builds the production DocuSeal image for Bennett Legal's retainer signing. The branch `bennett-legal` is upstream DocuSeal plus a few normal commits (`bennett/NOTICE.md` lists them), and this folder. Infrastructure (the gateway, the host stack, AWS) lives in the firm's private repository.

## Retained outgoing retainer mail

`BENNETT_MAIL_ARCHIVE_ENABLED=true` enables the SMTP message archive. Deploy this implementation before selecting that setting. It writes submitted MIME, including attachments, plus a SHA-256, envelope recipients and native record context under `$WORKDIR/bennett-mail-archive`. The host's private document volume and existing hourly offsite document sync cover these unique files; no download route or ActiveStorage blob is created. Keep the files private, preserve their unique names and do not add an expiration policy to that backup prefix.

The archive interceptor runs after sender configuration and plain-text generation. An archive-preparation failure stops before SMTP. A separate receipt records completion of the mail delivery callback; receipt failure after submission logs a content-free review message and cannot trigger another send. Prepared messages may be unsent, and neither receipt proves inbox delivery or reading. This feature archives SMTP retainer mail only; it does not backfill old message bodies, export Resend delivery events or change Graph mail, provider selection, recipients or signing links. Accept an offsite restored MIME and its attachment before calling this retention active.

## Layout

| Path | What it is |
|---|---|
| `Dockerfile.bennett`, `docker-bake.hcl` | The production image: upstream's own `Dockerfile`, unmodified, then this layer |
| `launch.rb`, `source_check.rb` | Container entry point. Refuses to start if a Bennett change is missing or the database, queue or keys are misconfigured |
| `puma.rb`, `storage.yml` | Upstream Puma config with a configurable bind; private cache metadata for stored objects |
| `rds-global-bundle.pem`, `ca-provenance.json` | Public AWS RDS trust anchors |
| `NOTICE.md` | Modification and source notice, shipped in the image |
| `test/` | Bennett tests: `ruby bennett/test/run.rb`, `node --test bennett/test/mail_assets.test.mjs`, plus `node bennett/test/branding_layout.test.cjs` (Playwright) |
| `ci/` | The nightly pipeline's scripts and the production-mode smoke test |

## Staff sign-in

The staff workspace can use the same Cloudflare Access email-code login type as JUD, with no second DocuSeal password for an account without native authenticator verification. This is an explicit host deployment selection:

```sh
BENNETT_STAFF_ACCESS_ENABLED=true
BENNETT_STAFF_ACCESS_HOST=sign-staff.bennettlegal.com
BENNETT_STAFF_ACCESS_TEAM=bennettlaw
BENNETT_STAFF_ACCESS_AUD=<the staff application's 64-character audience tag>
```

The gateway must forward only the assertion it has verified for the staff host. Rails independently verifies RS256 signatures against the fixed team's HTTPS certificate endpoint, issuer, staff audience, expiry, issued-at, human email and application-token type. Native administration requires a matching existing active user and account. Account permissions and lockouts remain authoritative; no user is automatically created. A configured native authenticator still requires its existing password and code. Cookies or an asserted email header alone cannot grant staff access. Sign-out clears the native session and goes to Cloudflare's logout endpoint. Incomplete enabled configuration fails at boot. With the selection off, upstream authentication remains available.

Every active Bennett Legal JUD user can review signing documents and audit history at `https://jud.bennettlegal.com/retainers`. An Access-authenticated staff viewer without a native account is sent there for JUD's own active-account authorization. No separate native account is needed for viewing, and no native editing permissions are created. The Access application uses JUD's managed staff group while retaining its own twelve-hour session lifetime.

For an existing active native account, email verification at `/sign_in` opens `/submissions`. The staff header links to **JUD retainers**, **All submissions**, **Completed**, templates and settings. Submission details and event timelines use the same staff theme; frame/modal responses retain their existing behavior. Appearance can follow the system or use light/dark mode. DocuSeal's logo and attribution remain visible.

The staff interface uses JUD's compact navigation, page headings, Inter/system font stack and slate/charcoal surfaces. Templates and submissions appear as flat lists. Settings retain their permission-aware navigation, with a horizontal menu on phones. The editor, document viewer, menus, dialogs and event history share the same controls and appearance preference. Dialogs contain focus and restore it to their trigger. Staff asset URLs carry a revision query so a browser does not retain an older theme after an update.

Search and status/date/author/folder filters stay available on staff submission lists, including small or empty lists, completed submissions, archives and each template's submissions. Queries run across the authorized records before pagination; changing a search or filter starts from the first page. The submissions dashboard reviews existing signing requests and has no template-upload, template-create or document-dropzone prompt. Template management remains under Templates.

Staff lists use compact document, recipient, status and action rows. Spanish retainers show an **Español** badge in template lists, submission lists and document headings. Language comes from the submission's frozen document schema, then the template's document schema; older Bennett imports also recognize the exact Spanish retainer heading. Unknown or mixed-language documents are not guessed from a staff or client preference. Practice titles show a shorter document name alongside an explicit **Practice · not a contract** marker; stored names and document contents are unchanged.

Validation includes `bundle exec ruby bennett/test/staff_access.rb` (real RSA/JWT checks), `node bennett/test/staff_layout.test.cjs` (the real navbar ERB and theme assets at mobile/desktop widths), and `bennett/ci/rails/staff_access.rb` in the production-mode smoke stack. The latter checks actual Rails/Devise sessions, CSRF, logout, revoked users, the authenticator flow and rendering of the template, editor and settings sections inside a rolled-back synthetic transaction. No real email or document is used.

## Build locally

```sh
echo "3.3.5+bennett.local" > .version
docker buildx bake -f bennett/docker-bake.hcl --load      # bennett-docuseal:local, linux/amd64
ruby bennett/test/run.rb
```

## Nightly pipeline

`.github/workflows/bennett-nightly.yml` runs at 07:00 UTC and on demand (`gh workflow run bennett-nightly.yml --ref bennett-legal`). If squash lost the reviewed upstream history, it first restores the exact pinned PR #25 head only when the merge leaves the complete current source tree unchanged. A changed PR reference, source difference or merge conflict stops the run. Existing validation and publication gates remain required. The `verify` job, which has no write access to the repository:

1. Merges upstream `docusealco/docuseal` `master` into a work copy of `bennett-legal`. On a conflict, or if upstream changed workflow files, it stops and opens or updates one issue labelled `upstream-merge`.
2. Runs the Bennett tests and the browser layout test.
3. Builds the image for linux/amd64 and scans it with Trivy. It fails on any HIGH or CRITICAL finding. `ci/trivyignore.yaml` stays empty: findings are fixed, not accepted.
4. Runs `ci/run-smoke.sh`: postgres, valkey, the new image and the production gateway image (pulled from ECR by digest), configured like production (non-root, read-only, no capabilities, internal data network). It bootstraps a synthetic account the way the host's `bootstrap.rb` does, then acts as JUD, a visitor and two signers (`ci/smoke.mjs`):
   - every DocuSeal API call JUD makes, with JUD's headers and the checks JUD applies to the answers (template representation, PDF bytes, clone, submission fields, external-ID lookup, invite, expiry);
   - the practice-stamp `PUT /api/templates/:id` and its re-read;
   - the gateway's refusals and headers, and the signer assets it serves;
   - a Spanish client and an attorney signing in headless Chromium through the gateway, including the email codes, the recipient-order patch refusing the attorney's early write, the signed PDF with its digital signature, the audit log, the signed webhooks and the signed-copy email;
   - every email it receives: the intake nurture letterhead in light mode, dark mode and Outlook's dark mode (painted in the browser, with a dark screenshot saved), DocuSeal's attribution, and a plain-text part that starts with the eyebrow rather than the stylesheet. The logo and social icons are inline MIME attachments from `public/packs/bennett-mail-*.png`; no remote image download is required. Before rendering, the test retrieves the actual Mailpit parts, checks their bytes against that artwork, and confirms every image loads with networking blocked. A separate Rails check serializes and reparses 14 mail types, including English/Spanish invitations and copies, OTP, staff and account messages, without delivering them. These checks do not replace verification in an actual Outlook inbox.
5. Publishes only if all of that passed, from `bennett-legal`, with the AWS role: it pushes the tested image to ECR as `bl-<commit>`. The `publish` job then pushes the merge to `bennett-legal` (fast-forward only) and tags the same digest `verified-<yyyymmdd>-<commit>` in ECR and in git.

A commit that already has a verified image is rebuilt every night but republished only once a week, for current Alpine packages. Without the AWS role the run still merges, tests, builds, scans and smoke-tests, but with the edge talking to DocuSeal directly (no gateway checks), and publishes nothing.

Repository variables: `AWS_ROLE_ARN`, `AWS_REGION` (default `us-east-1`), `ECR_REPOSITORY` (`<account>.dkr.ecr.<region>.amazonaws.com/bennett-docuseal`) and `GATEWAY_IMAGE` (the production gateway, `…/bennett-docuseal-gateway@sha256:…`). Update `GATEWAY_IMAGE` whenever production's gateway changes.

The production server deploys the newest `verified-*` image with `host.py update` (in the private repository), which backs up first and rolls back on a failed health check.

## When the nightly stops

- **Merge issue:** merge by hand as the issue says, run the tests, push. The next passing run closes the issue.
- **Tests:** `source_check.rb` failing means a merge lost a Bennett change; `test_storage.rb` failing means upstream changed `config/storage.yml` (carry the change into `bennett/storage.yml`).
- **Smoke test:** the artifact `smoke-test-<run>` has `results.json`, screenshots and the stack's logs. `template representation matches the pinned one` failing means DocuSeal now returns templates differently than the version JUD enrolled its templates on; every approved template's pinned hash in JUD (`LIVE_TEMPLATE_DRIFT`) would drift, so update JUD before `ci/expected/template-projection.json`. The pinned file was recorded from the production image (`bennett-docuseal@sha256:e2dc9ab7…`, DocuSeal 3.3.4) on 2026-11-03.
- **Trivy:** the nightly keeps one issue, "Security: image findings need review" (label `image-security`), listing every finding until a scan is clean. Dependabot (`.github/dependabot.yml`) opens security PRs for the gems, JavaScript packages, base image and Actions once Dependabot security updates are on in the repository settings. Fix it in the image. Take the upstream fix or a newer dependency, or remove or upgrade the vulnerable package in `Dockerfile.bennett` (as with Ruby's built-in json). Don't add exceptions to `ci/trivyignore.yaml` without the owner's sign-off.

### Preserve upstream merge history

For an upstream-sync pull request, use GitHub's **Create a merge commit** option. Squash or rebase merging can copy the updated files while losing the upstream ancestry, causing the nightly to attempt the same merge and conflicts again.

If the interface defaults to squash, use `gh pr merge <PR_NUMBER> --repo bennettlegal/docuseal --merge` after checks pass. For a draft history-repair PR, first run `gh pr ready <PR_NUMBER> --repo bennettlegal/docuseal`.

After merging, fetch both `origin` and `upstream`, then verify `git merge-base --is-ancestor upstream/master origin/bennett-legal` succeeds. For a history-repair PR, preserve its merge commits too; it records an already-reviewed sync without changing application files.

## Atomic signing and unsigned expiry

Submission reads expose `bennett_atomic_signing_expiry: true` in this build. JUD can send `PUT /api/submissions/:id` with `expire_at` and `bennett_unsigned_only: true`; the update returns HTTP 409 with `{"error":"BENNETT_UNSIGNED_EXPIRY_REFUSED"}` if any recipient has completed or declined, without applying any requested changes. Without that flag, ordinary expiry retains its existing behavior. Both modes share the submission row lock with public signer writes and API completion, and those writes recheck their lifecycle and signing order after acquiring the lock.

The wrapped signer actions dispatch completion/invitation jobs, decline mail and related webhook/reindex work through `ActiveRecord.after_all_transactions_commit`. Workers therefore read the committed signature or delegated recipient, and rollback drops the dispatch. This includes the bulk Sidekiq calls inside the webhook and search helpers; global queue behavior is unchanged.

`bundle exec rspec spec/requests/bennett_atomic_signing_expiry_spec.rb` tests actual commits on separate PostgreSQL connections. It waits for `pg_blocking_pids` to establish each interleaving: signing commits first and unsigned expiry refuses, or expiry commits first and stale completion, value, decline, API completion, invitation, signature upload/prefill and delegation requests cannot write. It also reads signer state from an independent worker connection at dispatch time and checks that rollback drops the dispatch. The spec checks the capability on a submission read and ordinary expiry compatibility. The standard push CI runs this spec; it requires PostgreSQL and the complete Rails test bundle.

## JUD document reference

With **Add signature ID to the documents** enabled, newly generated JUD agreement previews and results show `DocuSeal Document ID: …` in the upper-left margin of every page. The 8-point header uses the native per-submission reference, so it agrees with the existing footer and audit reference and remains stable across signing stages. Separate agreements have separate references. A PDF metadata marker prevents duplicate headers and rejects a mismatched reference.

The header requires validated JUD issuance/firm context. Ordinary uploads retain their prior behavior. No fixed identifier is added to reusable templates, and this code does not regenerate stored signed documents. `ci/rails/document_reference.rb` checks both real renderers in the disposable smoke database, including account setting, context scope, duplicate prevention and reference stability.

Unsigned preview generation serializes concurrent requests per submitter and validates the exact source inventory before cache reuse. Browser acceptance makes simultaneous first downloads and a later read; the Rails fixture also seeds duplicate and wrong-source caches and requires repair to one preview per source.

Unsigned JUD downloads use a cached, prefilled preview so the client receives the same dynamic reference before signing. Pending automatic dates stay blank; completion fills the actual account-timezone signing date. `ci/jud-retainer-flows.mjs` completes four independent private-link agreements (English/Spanish, desktop/mobile) in fresh browser sessions. It checks recipient order, refused early mutations/downloads, unchecked consent, locked values, no email code, staff case/lead links, recipient isolation, completion and signed webhooks. `ci/rails/retainer_flow_evidence.rb` then reads the exact browser-downloaded unsigned, signed and audit artifacts and requires their native references, content, hashes and timestamps to agree. All identities and documents are synthetic; mail stays in Mailpit.

## PDF signing certificate compatibility

New certificates use positive serial numbers of at most 128 bits, as upstream has since 3.4.5 (this fork used 159 bits before), so their DER INTEGER encoding stays within [RFC 5280 section 4.1.2.2 and appendix B](https://www.rfc-editor.org/rfc/rfc5280#section-4.1.2.2)'s 20-octet limit. The previous 160-bit generator produced a required leading zero octet, exceeding that limit. A controlled pair of otherwise equivalent PDFs reproduced acceptance of the smaller serial and rejection of the oversized serial in Poppler/NSS, while OpenSSL verified both cryptographic signatures.

Every private-link flow now verifies the actual final seal with OpenSSL against the exact disposable account root, checks all certificate serials and full-file coverage, and independently verifies it with Poppler/NSS. The smoke runner needs `pdfsig` and `certutil` (`poppler-utils` and `libnss3-tools` on Ubuntu).

Updating this image changes future certificate generation; it does not replace an existing account's signing key or certificate chain. Before client rollout, the release owner must inspect the current public signing chain, retain its existing configuration in the normal protected backup, and select a newly generated conforming chain if its serials exceed 159 bits. Accept a fresh EN/ES signed output with both verifiers afterward. Preserve previously completed PDFs and their original audit/certificate evidence.

## JUD record context in staff email

JUD can attach `metadata.bennett_jud_context` to the firm submitter using the supported API. Version `jud-retainer-email/1` contains `issuance_id`, `record_type` (`case` or `lead`), `reference`, `url` and `client_name`. The native helper requires the matching submission `bennett_issuance_id`, the preserved second signing role/external ID, the exact context keys, and a supported HTTPS URL on `jud.bennettlegal.com`. It adds context only for the firm signer or active staff in the same native account, excluding the Client role even if that address has a native staff account.

Invitations/resends, completion and decline notices, and lawyer signed copies show the record reference and link. Existing custom invitation links are retained without a duplicate section. JUD-tagged copy mail is built separately for each original recipient; Client and mixed-recipient messages do not receive the internal section. Missing/invalid context leaves ordinary mail behavior intact. Existing delivery choices, permissions, signing state and PDF contents remain authoritative. This release does not enable additional notifications.

Completion/decline administration links and the `{submission.link}` variable use the validated Access staff host when staff access is enabled. Signing and signed-document links keep their public host. An invalid staff configuration omits its administration link without blocking the email.

`ci/rails/jud_email_context.rb` runs in the disposable smoke database and rolls back its synthetic records. It checks actual HTML/plain-text MIME, both languages and record types, custom bodies, early decline, nested API metadata, subject/header safety, recipient grouping and isolation. All mail checks run without delivery. Deploy a verified image through the existing host owner; JUD must also supply the matching metadata. A new full-flow pilot must confirm the actual inbox and JUD links.


## Shared printed client names

JUD can supply both client names as one locked FullName value, with the existing one client recipient and signature. For a validated JUD submission, the native renderer reduces the readonly client FullName text size only when needed to fit its existing rectangle. Ordinary names retain their original size; other fields and ordinary uploads keep their previous rendering. Text that cannot fit at the four-point floor fails instead of being cut off. Stored completed PDFs are preserved. The document-reference smoke fixture verifies complete long EN/ES names in both unsigned previews and result generation.

## One-off agreements from JUD

Some agreements are written for one case, such as the page that adds a second client and attaches the first client's signed agreement. JUD prepares the finished PDF and adds it to its normal clone call:

```
POST /api/templates/:id/clone
{ "name": "...", "external_id": "...", "folder_name": "...",
  "bennett_pdf": {
    "documents":  [{ "name": "Agreement", "file": "<base64 PDF>" }],
    "submitters": [{ "name": "First client", "order": 0 }, { "name": "New client", "order": 0 }, { "name": "Attorney", "order": 1 }],
    "fields":     [{ "name": "Signature", "role": "First client", "type": "signature", "title": "...",
                     "areas": [{ "document": 0, "page": 0, "x": 0.1, "y": 0.8, "w": 0.3, "h": 0.05 }] }] } }
```

- Without `bennett_pdf` the call is DocuSeal's own clone. With it, `:id` only proves access to the account; nothing of that template is copied.
- The answer is the new template in DocuSeal's usual form. Nothing is sent. JUD reads the template back and creates the submission in its own call. An image from before 2026-12-30 ignores `bennett_pdf` and returns a plain clone, so JUD must check what came back.
- Field positions are fractions of the page, measured from the top left. Types: signature, initials, date, checkbox, text. A field can also have `title`, `description`, `required` (default true), `readonly`, `default_value` and `preferences` (`format`, `font_size` 6–24, `valign`, `with_signature_id`). At most 5 documents, 200 pages in each, 5 submitters and 100 fields.
- People sign the result, so nothing is guessed: an unknown key, a value of the wrong type (`"true"` for `true`), a field that is not on a page (only a checkbox can have no place), a submitter without a required signature, a signature, initials or checkbox that is already filled in or locked (DocuSeal would count it as done), an encrypted PDF, or a page that is damaged or more than five times as long as it is wide is refused with 422 before anything is saved.
- Code: `lib/bennett_pdf_template.rb`. Tests: `spec/requests/bennett_pdf_template_spec.rb`, and `bennett/ci/one-off-agreement.mjs` in the smoke test.

### Two people, one inbox

A couple can sign from one email address. Both are in the same step; each has their own page, signature and audit entry. When one of them has finished, their link opens the other person's page while that person still has to sign (`lib/bennett_shared_inbox.rb`). Each page says whose turn it is and who already signed (`turn` there, shown by `public/packs/bennett-signing-v1.js`). If one of them declines, the other's link opens that page, which says so, whether or not they had signed.

- Only in submissions made through the API. On a public link anyone can type any email address, so there an address proves nothing. Agreements that staff send by hand work as before.
- Only between submitters with the same explicit `order`. A finished client's link never opens the page of the lawyer or anyone else at another step, whoever shares the address, and agreements without `order` work as before.
- DocuSeal remembers a signature per email address, so the second person would have been offered the first person's. A signature remembered from a signing link is now offered only to the same name at the same address, and never to another signer of the same agreement.
- The second person may never have had an email of their own. The audit log then shows their page views, consent and signature, but no sent or clicked email, and the sender should keep its own note that they used the first person's email.
