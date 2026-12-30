// The agreement that adds a second client (JUD lib/signing co-client): JUD sends
// finished pages with its clone call, two people sign from one email address in
// one sitting, then the lawyer. Started by smoke.mjs; everything is synthetic.
import { randomUUID } from 'node:crypto';
import { writeFileSync } from 'node:fs';
import { join } from 'node:path';
import { PDFDocument, StandardFonts } from 'pdf-lib';

export async function runOneOffAgreement({ run, OUT, SIGN, check, step, jud, api, pdf, mail, signerLink, signerContext,
  watch, completeForm, mailCount, until, sha256 }) {
  await step('one-off agreement signed by two people from one inbox', async () => {
    const contexts = [];
    const open = async () => {
      const context = await signerContext();
      contexts.push(context);
      return context.newPage();
    };
    try {
      const file = await PDFDocument.create();
      const font = await file.embedFont(StandardFonts.Helvetica);
      for (const title of ['Agreement to Add a Client (synthetic)', 'Exhibit A (synthetic)']) {
        file.addPage([612, 792]).drawText(title, { x: 72, y: 700, size: 14, font });
      }
      const bytes = Buffer.from(await file.save());
      const id = randomUUID();
      const inbox = `home-${id.slice(0, 8)}@example.test`, lawyer = `lawyer-${id.slice(0, 8)}@example.test`;
      const area = (page, x, y, w = 0.25, h = 0.04) => ({ document: 0, page, x, y, w, h });
      const client = (role, name, x) => [
        { name: 'ElectronicConsent', role, type: 'checkbox', title: `${name}: I agree to sign electronically`, areas: [] },
        { name: 'Signature', role, type: 'signature', title: `${name}: sign here`, areas: [area(0, x, 0.7)] },
        { name: 'DateSigned', role, type: 'date', readonly: true, default_value: '{{date}}',
          preferences: { format: 'MM/DD/YYYY' }, areas: [area(0, x, 0.76, 0.2, 0.02)] },
        { name: 'Initials', role, type: 'initials', title: `${name}: initial here`, areas: [area(1, x, 0.9, 0.12, 0.03)] }
      ];
      const fields = [...client('First client', 'Alex Sample', 0.1), ...client('New client', 'Sam Sample', 0.5),
        { name: 'AttorneySignature', role: 'Attorney', type: 'signature', areas: [area(0, 0.1, 0.85)] }];
      const template = await api('POST', `/templates/${run.templateId}/clone`, { name: 'Agreement to Add a Client', external_id: `one-off:${id}`,
        folder_name: 'JUD one-off agreements', bennett_pdf: { documents: [{ name: 'Agreement', file: bytes.toString('base64') }], fields,
          submitters: [{ name: 'First client', order: 0 }, { name: 'New client', order: 0 }, { name: 'Attorney', order: 1 }] } });
      const roles = Object.fromEntries(template.submitters.map(role => [role.uuid, role.name]));
      check('one-off agreement is stored exactly as JUD sent it', sha256(await pdf(template.documents[0].url)) === sha256(bytes)
        && template.preferences.submitters_order === 'preserved' && template.shared_link === false
        && JSON.stringify(template.submitters.map(role => [role.name, role.order])) === JSON.stringify([['First client', 0], ['New client', 0], ['Attorney', 1]])
        && JSON.stringify(template.fields.map(field => [roles[field.submitter_uuid], field.name, field.type])) === JSON.stringify(fields.map(field => [field.role, field.name, field.type])));

      const since = Date.now();
      const created = await jud.create({ template_id: template.id, send_email: false, send_sms: false, submitters_order: 'preserved',
        expire_at: new Date(Date.now() + 7 * 86400_000).toISOString(), variables: { bennett_co_client_request: id },
        submitters: [['First client', 'Alex Sample', inbox], ['New client', 'Sam Sample', inbox], ['Attorney', 'Lee Lawyer', lawyer]]
          .map(([role, name, email], index) => ({ role, name, email, external_id: `one-off:${id}:${index}`, send_email: false, metadata: { lang: 'en' } })) });
      const [first, second, attorney] = ['First client', 'New client', 'Attorney'].map(role => created.find(signer => signer.role === role));
      const submissionId = first.submission_id;
      await api('PUT', `/submitters/${first.id}`, { send_email: true, completed_redirect_url: `https://${SIGN}/s/${second.slug}` });
      const invitation = await mail(inbox, /ready to sign/i, since);
      check('one email goes to the shared inbox, with the first person\'s link', signerLink(invitation) === `https://${SIGN}/s/${first.slug}`
        && await mailCount(inbox) === 1);

      const page = await open(), seen = watch(page);
      await page.goto(signerLink(invitation), { waitUntil: 'load' });
      await completeForm(page, 'one-off-first', true, () => page.url().includes(second.slug));
      check('the second person\'s page opens right after the first one signs', page.url().includes(second.slug));
      await page.waitForSelector('submission-form', { state: 'attached', timeout: 60_000 });
      const turn = await page.locator('.bennett-guide-turn').innerText().catch(() => '');
      check('the second person\'s page says whose turn it is', turn.includes('Sam Sample, it is your turn to sign') && turn.includes('Alex Sample already signed'), turn);
      // DocuSeal remembers signatures by email address; one person's must not be offered to the other.
      const offered = await page.locator('submission-form').getAttribute('data-prefill-signature');
      check('the first person\'s signature is not offered to the second', !offered);

      const later = await open();
      await later.goto(signerLink(invitation), { waitUntil: 'load' });
      check('the same emailed link brings the second person back to their own page', later.url().includes(second.slug));
      const early = await open();
      await early.goto(`https://${SIGN}/s/${attorney.slug}`, { waitUntil: 'load' });
      check('the lawyer waits for both people', !(await early.locator('submission-form').count()));

      await completeForm(page, 'one-off-second', true);
      const both = await until(async () => {
        const value = await jud.submission(submissionId);
        return value.submitters.filter(signer => signer.completed_at).length === 2 && value;
      }, 60_000, 'both people');
      const signatures = [first, second].map(signer => Object.fromEntries(both.submitters.find(s => s.id === signer.id).values.map(v => [v.field, v.value])));
      check('each person has their own consent, signature and initials', signatures.every(values => values.ElectronicConsent === true && values.Signature && values.Initials)
        && signatures[0].Signature !== signatures[1].Signature && signatures[0].Initials !== signatures[1].Initials);

      await jud.invite(attorney.id);
      const attorneyPage = await open();
      await attorneyPage.goto(signerLink(await mail(lawyer, /ready to sign/i, since)), { waitUntil: 'load' });
      await completeForm(attorneyPage, 'one-off-attorney');
      const done = await until(async () => {
        const value = await jud.submission(submissionId);
        return value.status === 'completed' && value.combined_document_url && value;
      }, 180_000, 'the signed agreement', 2000);
      const signed = await pdf(done.combined_document_url);
      writeFileSync(join(OUT, 'one-off-agreement-signed.pdf'), signed);
      check('the signed file has every page and the audit pages', (await PDFDocument.load(signed, { updateMetadata: false })).getPageCount() > 2);
      check('one-off signer pages had no script errors, CSP or refused requests', !seen.problems.length && !seen.refused.length, seen);
    } finally {
      await Promise.all(contexts.map(context => context.close()));
    }
  });
}
