# frozen_string_literal: true

# Bennett Legal: JUD sends the finished pages of a one-off agreement with its clone call.
describe 'Bennett one-off agreements' do
  let(:account) { create(:account) }
  let(:author) { create(:user, account:) }
  let(:source) { create(:template, account:, author:, only_field_types: %w[text]) }
  let(:headers) { { 'x-auth-token': author.access_token.token } }
  let(:pdf) { Rails.root.join('spec/fixtures/sample-document.pdf').binread }
  let(:area) { { document: 0, page: 0, x: 0.1, y: 0.8, w: 0.3, h: 0.05 } }
  let(:bennett_pdf) do
    {
      documents: [{ name: 'Agreement', file: Base64.strict_encode64(pdf) }],
      submitters: [{ name: 'First client', order: 0 }, { name: 'New client', order: 0 },
                   { name: 'Attorney', order: 1 }],
      fields: [
        { name: 'Consent', role: 'First client', type: 'checkbox', title: 'I agree', areas: [] },
        { name: 'Signature', role: 'First client', type: 'signature', title: 'Alex Sample: sign here', areas: [area] },
        { name: 'Signature', role: 'New client', type: 'signature', preferences: { with_signature_id: false },
          areas: [area.merge(x: 0.5)] },
        { name: 'Date', role: 'New client', type: 'date', readonly: true, default_value: '{{date}}',
          preferences: { format: 'MM/DD/YYYY', font_size: 9, valign: 'center' }, areas: [area.merge(y: 0.9)] },
        { name: 'Signature', role: 'Attorney', type: 'signature', areas: [area.merge(y: 0.7)] }
      ]
    }
  end

  def send_pages(change = {})
    post "/api/templates/#{source.id}/clone",
         headers:, as: :json,
         params: { name: 'Agreement for Alex and Sam', external_id: 'co-client:1', folder_name: 'JUD agreements',
                   bennett_pdf: bennett_pdf.merge(change) }
  end

  it 'makes a template from the pages, signers and fields in the call' do
    send_pages

    expect(response).to have_http_status(:ok)

    body = response.parsed_body
    template = Template.find(body['id'])
    uuids = body['submitters'].to_h { |submitter| submitter.values_at('name', 'uuid') }

    expect(body.slice('name', 'external_id', 'folder_name', 'shared_link', 'preferences'))
      .to eq('name' => 'Agreement for Alex and Sam', 'external_id' => 'co-client:1', 'folder_name' => 'JUD agreements',
             'shared_link' => false, 'preferences' => { 'submitters_order' => 'preserved' })
    expect(body['submitters'].pluck('order')).to eq([0, 0, 1])
    expect(template.author).to eq(author)
    expect(template.documents.sole.download).to eq(pdf)
    expect(body['documents'].sole['filename']).to eq('Agreement.pdf')
    expect(body['fields'].pluck('submitter_uuid')).to eq(uuids.values_at('First client', 'First client', 'New client',
                                                                         'New client', 'Attorney'))
    expect(body['fields'].first).to include('type' => 'checkbox', 'title' => 'I agree', 'required' => true,
                                            'areas' => [])
    expect(body['fields'].third['preferences']).to eq('with_signature_id' => false)
    expect(body['fields'].fourth).to include('readonly' => true, 'default_value' => '{{date}}',
                                             'preferences' => { 'format' => 'MM/DD/YYYY', 'font_size' => 9,
                                                                'valign' => 'center' })
    expect(body['fields'].second['areas']).to eq([{ 'x' => 0.1, 'y' => 0.8, 'w' => 0.3, 'h' => 0.05, 'page' => 0,
                                                    'attachment_uuid' => body['schema'].sole['attachment_uuid'] }])
    expect(source.reload.documents.count).to eq(1)
  end

  it 'can be sent to two people who share an email address, then the lawyer' do
    send_pages

    submitters = [['First client', 'home@example.com'], ['New client', 'home@example.com'],
                  ['Attorney', 'lawyer@example.com']].map do |role, email|
      { role:, email:, name: role, send_email: false }
    end

    post '/api/submissions', headers:, as: :json, params: { template_id: response.parsed_body['id'], submitters: }

    expect(response).to have_http_status(:ok)

    first, second, lawyer = Submission.last.submitters.order(:id)

    expect([first, second].map { |submitter| Submitters.current_submitter_order?(submitter) }).to eq([true, true])
    expect(Submitters.current_submitter_order?(lawyer)).to be(false)
  end

  # Every one of these is refused before anything is saved, with an answer JUD can read.
  def expect_refused(params)
    source

    expect do
      post "/api/templates/#{source.id}/clone", headers:, as: :json,
                                                params: { name: 'Agreement', folder_name: 'JUD agreements', **params }
    end.not_to(change { [Template, TemplateFolder, ActiveStorage::Blob].map(&:count) })

    expect(response).to have_http_status(:unprocessable_content), params.to_s.truncate(500)
    expect(response.parsed_body['error']).to be_present
  end

  def expect_each_refused(key, values)
    values.each { |value| expect_refused(bennett_pdf: bennett_pdf.merge(key => value)) }
  end

  def document(file, name = 'Agreement')
    { name:, file: Base64.strict_encode64(file) }
  end

  # The signature everyone needs, plus one more field with something wrong in it.
  def with_field(field)
    [*bennett_pdf[:fields], { name: 'Extra', role: 'Attorney', type: 'text', areas: [area], **field }]
  end

  it 'refuses a call that is not an agreement at all' do
    [nil, 'pages', 1, true, [], [bennett_pdf], {}, bennett_pdf.except(:fields), bennett_pdf.merge(extra: 1),
     bennett_pdf.merge(documents: { name: 'Agreement' })].each { |value| expect_refused(bennett_pdf: value) }
  end

  it 'refuses names it cannot store' do
    [{ name: "Agree\u0000ment" }, { name: 7 }, { external_id: "co\u0000client" }, { folder_name: "JUD\u0000" },
     { folder_name: ['JUD'] }].each { |label| expect_refused(bennett_pdf:, **label) }
  end

  it 'refuses documents it cannot read, or would have to change' do
    encrypted = HexaPDF::Document.new(io: StringIO.new(pdf)).then do |doc|
      doc.encrypt(owner_password: 'made-up', permissions: [])
      StringIO.new.tap { |io| doc.write(io) }.string
    end

    wrong = [
      [], Array.new(6) { document(pdf) }, [document('<html></html>')], [document("junk#{pdf}")],
      [document('%PDF-1.7 broken')], [document(encrypted)], [{ name: 'Agreement', file: 'not base64' }],
      [document(pdf, '')], [document(pdf, 7)], [document(pdf, "Agree\u0000ment")], [{ name: 'Agreement' }]
    ]

    expect_each_refused(:documents, wrong)
  end

  it 'refuses pages that cannot be shown to the person who signs' do
    pages = lambda do |*sizes|
      doc = HexaPDF::Document.new
      sizes.each { |width, height| doc.pages.add([0, 0, width, height]) }
      StringIO.new.tap { |io| doc.write(io, validate: false, optimize: false) }.string
    end

    letter = [612, 792]
    first, *, last = (whole = pages.call(*[letter] * 20)).scan(%r{<</Type/Page/.*$})
    damaged = [whole.sub(first, '1'), whole.reverse.sub(last.reverse, '1').reverse]

    expect(damaged.map(&:size).uniq).to eq([whole.size - first.size + 1])

    expect_each_refused(:documents, [
                          [document(pages.call([600, 3100]))], [document(pages.call([3100, 600]))],
                          [document(pages.call(*[letter] * 201))], [document(pdf), document(pages.call)],
                          *damaged.map { |file| [document(file)] }
                        ])

    # A phone photo saved as a PDF, and a long scan, are fine.
    send_pages(documents: [document(pages.call([612, 1008], [2550, 3300], [600, 2900]))])
    expect(response).to have_http_status(:ok)
  end

  it 'refuses signers who are not clearly different people in a clear order' do
    everyone = bennett_pdf[:submitters]
    wrong = [
      [], Array.new(6) { |index| { name: "Client #{index}", order: 0 } }, [{ name: 'Attorney' }],
      [*everyone, { name: ' ', order: 0 }], [*everyone, { name: 'attorney ', order: 0 }],
      [*everyone, { name: 'Nobody gave me anything to sign', order: 0 }]
    ]
    wrong += [nil, '0', 1.9, -1, true].map { |order| [*everyone.first(2), { name: 'Attorney', order: }] }

    expect_each_refused(:submitters, wrong)
  end

  it 'refuses fields that would not mean what they say' do
    clients = bennett_pdf[:fields].first(4)
    wrong = [
      [], Array.new(101) { bennett_pdf[:fields].last }, clients,
      [*clients, bennett_pdf[:fields].last.merge(required: false)],
      [*clients, bennett_pdf[:fields].last.merge(readonly: true)]
    ]
    wrong += [
      { role: 'Someone else' }, { type: 'payment' }, { type: nil }, { name: '' }, { surprise: true },
      { readonly: 'true' }, { required: 'false' }, { required: nil }, { default_value: { a: 1 } }, { title: 7 },
      { preferences: 'MM/DD/YYYY' }, { preferences: { formula: '1' } },
      { preferences: { font_size: '9' } }, { preferences: { font_size: 900 } }, { preferences: { valign: 'left' } }
    ].map { |change| with_field(change) }

    expect_each_refused(:fields, wrong)
  end

  # DocuSeal takes a value that is already there as signed, initialed or agreed to.
  it 'refuses a signature, initials or consent that is filled in or locked beforehand' do
    [%w[signature hello], %w[initials AS], %w[checkbox true]].each do |type, value|
      expect_refused(bennett_pdf: bennett_pdf.merge(fields: with_field(type:, default_value: value)))
      expect_refused(bennett_pdf: bennett_pdf.merge(fields: with_field(type:, readonly: true)))
    end
  end

  it 'refuses fields that are not on a page' do
    wrong = [nil, [], 'x', [1], { page: 0 }].map { |areas| with_field(areas:) }
    wrong += [
      { page: 99 }, { page: -1 }, { page: 0.9 }, { page: '0' }, { page: 10**30 }, { document: 1 }, { document: -1 },
      { document: 10**30 }, { x: 0.9 }, { y: 0.99 }, { x: -0.1 }, { y: -0.1 }, { w: 0 }, { h: 0 }, { w: -0.1 },
      { y: 'low' }, { y: '0.5' }, { y: nil }, { option: 'a' }
    ].map { |change| with_field(areas: [area.merge(change)]) }

    expect_each_refused(:fields, wrong)
  end

  it 'keeps a field optional only when the call says so' do
    send_pages(fields: with_field(name: 'Note', required: false))

    expect(response).to have_http_status(:ok)
    expect(response.parsed_body['fields'].pluck('required')).to eq([true, true, true, true, true, false])
  end

  it 'tells the webhooks about the new template, like a normal clone' do
    create(:webhook_url, account:, events: ['template.created'])

    expect { send_pages }.to change(SendTemplateCreatedWebhookRequestJob.jobs, :size).by(1)
  end

  it 'removes the template when its pages cannot be stored' do
    source
    allow(Templates::ProcessDocument).to receive(:call).and_raise(IOError)

    expect { send_pages }.to raise_error(IOError)
    expect(Template.where.not(id: source.id)).to be_empty
  end

  it "does not accept another account's template or a missing key" do
    source

    post "/api/templates/#{source.id}/clone", params: { bennett_pdf: }, as: :json
    expect(response).to have_http_status(:unauthorized)

    post "/api/templates/#{source.id}/clone", params: { bennett_pdf: }, as: :json,
                                              headers: { 'x-auth-token': create(:user).access_token.token }
    expect(response).to have_http_status(:forbidden)
  end
end
