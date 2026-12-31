# frozen_string_literal: true

RSpec.describe Submissions::GenerateResultAttachments do
  [[160, 60], [300, 30]].each do |width, height|
    it "generates a completed signature and its details in a #{width} by #{height}-point field" do
      author = create(:user)
      template = create(:template, author:, account: author.account, only_field_types: ['signature'])
      field = template.fields.sole
      field['preferences'] = { 'with_signature_id' => true, 'font_size' => 11 }
      field['areas'].sole.merge!('w' => width / 612.0, 'h' => height / 792.0)
      template.save!
      submission = create(:submission, :with_submitters, template:, created_by_user: template.author)
      signer = submission.submitters.sole
      Rails.root.join('spec/fixtures/sample-image.png').open do |io|
        signer.attachments.attach(io:, filename: 'signature.png', content_type: 'image/png')
      end
      signature = signer.attachments.last
      signer.update!(name: 'Synthetic Client', email: 'client@example.invalid', completed_at: Time.current,
                     values: { field.fetch('uuid') => signature.uuid })

      pdf = described_class.generate_pdfs(signer).values.sole
      bytes = StringIO.new
      pdf.write(bytes)
      result = HexaPDF::Document.new(io: StringIO.new(bytes.string))
      expect(result.pages.count).to eq(1)
      expect(result.pages.first[:Resources][:XObject]).to be_present
      text = Pdfium::Document.open_bytes(bytes.string) { |doc| doc.get_page(0).text }.gsub(/\s+/, '')
      expect(text).to include("ID:#{signature.uuid.upcase}", 'DigitallysignedbySyntheticClient',
                              '<client@example.invalid>')
    end
  end

  context 'when multiple signers complete a submission' do
    before do
      create(:encrypted_config, key: EncryptedConfig::ESIGN_CERTS_KEY,
                                value: GenerateCertificate.call.transform_values(&:to_pem))
    end

    def build_two_signer_submission(first_completed_at:, second_completed_at:)
      author = create(:user)
      template = create(:template, author:, account: author.account, submitter_count: 2,
                                   only_field_types: ['signature'])
      template.fields.each_with_index do |field, index|
        field['preferences'] = { 'with_signature_id' => true, 'font_size' => 11 }
        field['areas'].sole.merge!('y' => index.zero? ? 0.25 : 0.55, 'w' => 300 / 612.0, 'h' => 45 / 792.0)
      end
      template.save!

      submission = create(:submission, :with_submitters, template:, created_by_user: author)
      first_signer, second_signer = submission.submitters.order(:id).to_a

      signatures = [first_signer, second_signer].each_with_index.map do |signer, index|
        Rails.root.join('spec/fixtures/sample-image.png').open do |io|
          signer.attachments.attach(io:, filename: "signature-#{index}.png", content_type: 'image/png')
        end
        sig = signer.attachments.last
        field = template.fields.find { |f| f['submitter_uuid'] == signer.uuid }
        signer.update!(
          name: index.zero? ? 'First Synthetic' : 'Second Synthetic',
          email: index.zero? ? 'first@example.invalid' : 'second@example.invalid',
          completed_at: index.zero? ? first_completed_at : second_completed_at,
          values: { field.fetch('uuid') => sig.uuid }
        )
        sig
      end

      [submission, first_signer, second_signer, signatures.first, signatures.last]
    end

    def extract_pdf_text(attachment)
      Pdfium::Document.open_bytes(attachment.download) { |doc| doc.get_page(0).text }.gsub(/\s+/, '')
    end

    it 'raises on a failed predecessor lock instead of silently dropping the first signature, then recovers on retry' do
      stub_const('Submissions::EnsureResultGenerated::CHECK_EVENT_INTERVAL', 0)
      first_time = Time.current.change(usec: 0)
      _, first_signer, second_signer, first_sig, second_sig =
        build_two_signer_submission(first_completed_at: first_time, second_completed_at: first_time + 10.seconds)

      first_key = "result_attachments:#{first_signer.id}"
      LockEvent.create!(key: first_key, event_name: :start)

      first_key_polls = 0
      allow(LockEvent).to receive(:where).and_wrap_original do |original, *args, **kwargs|
        if kwargs[:key] == first_key
          first_key_polls += 1
          LockEvent.create!(key: first_key, event_name: :fail) if first_key_polls == 2
        end
        original.call(*args, **kwargs)
      end

      expect { Submissions::EnsureResultGenerated.call(second_signer) }
        .to raise_error(Submissions::EnsureResultGenerated::GenerationFailed)
      expect(LockEvent.where(key: "result_attachments:#{second_signer.id}").order(:id).pluck(:event_name))
        .to eq(%w[start fail])
      expect(second_signer.documents.reload).to be_empty

      allow(LockEvent).to receive(:where).and_call_original

      docs = Submissions::EnsureResultGenerated.call(second_signer)
      expect(docs.size).to eq(1)
      text = extract_pdf_text(docs.sole)
      expect(text).to include("ID:#{first_sig.uuid.upcase}", "ID:#{second_sig.uuid.upcase}")
    end

    it 'raises when a predecessor is missing an expected attachment instead of falling back to the unsigned PDF' do
      first_time = Time.current.change(usec: 0)
      _, first_signer, second_signer =
        build_two_signer_submission(first_completed_at: first_time, second_completed_at: first_time + 10.seconds)

      LockEvent.create!(key: "result_attachments:#{first_signer.id}", event_name: :complete)

      expect { described_class.call(second_signer) }
        .to raise_error(described_class::MissingPredecessorAttachments)
      expect(second_signer.documents.reload).to be_empty
    end

    it 'tie-breaks equal completed_at timestamps deterministically by submitter id' do
      same_time = Time.current.change(usec: 0)
      submission, first_signer, second_signer, first_sig, second_sig =
        build_two_signer_submission(first_completed_at: same_time, second_completed_at: same_time)

      expect(described_class.find_last_submitter(submission, submitter: first_signer)).to be_nil
      expect(described_class.find_last_submitter(submission, submitter: second_signer)).to eq(first_signer)
      expect(described_class.find_last_submitter(submission)).to eq(second_signer)

      docs = Submissions::EnsureResultGenerated.call(second_signer)
      text = extract_pdf_text(docs.sole)
      expect(text).to include("ID:#{first_sig.uuid.upcase}", "ID:#{second_sig.uuid.upcase}")
    end
  end
end
