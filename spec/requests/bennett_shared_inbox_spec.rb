# frozen_string_literal: true

# Bennett Legal: a couple can sign from one email address, each under their own name.
describe 'Bennett shared inbox signing' do
  let(:account) { create(:account) }
  let(:author) { create(:user, account:) }
  let(:template) do
    create(:template, account:, author:, submitter_count: 3, only_field_types: %w[signature],
                      preferences: { 'submitters_order' => 'preserved' }).tap do |template|
      template.submitters.each_with_index { |submitter, index| submitter['order'] = index == 2 ? 1 : 0 }
      template.save!
    end
  end
  let(:submission) { create(:submission, :with_submitters, template:, created_by_user: author) }
  let(:people) { submission.submitters.sort_by(&:id) }

  before do
    people.zip(['Alex Sample', 'Sam Sample', 'Lee Lawyer'], %w[home@example.com home@example.com lawyer@example.com])
          .each { |person, name, email| person.update!(name:, email:) }
  end

  def finish(person)
    person.update!(completed_at: Time.current)
  end

  it "opens the second person's page from the first person's finished link" do
    finish(people.first)

    get "/s/#{people.first.slug}"
    expect(response).to redirect_to("/s/#{people.second.slug}")

    finish(people.second)

    get "/s/#{people.first.slug}"
    expect(response).to redirect_to("/s/#{people.first.slug}/completed")
  end

  it 'works in either order' do
    finish(people.second)

    get "/s/#{people.second.slug}"
    expect(response).to redirect_to("/s/#{people.first.slug}")
  end

  it 'never opens the page of someone with another email address' do
    people.second.update!(email: 'sam@example.com')
    finish(people.first)

    get "/s/#{people.first.slug}"
    expect(response).to redirect_to("/s/#{people.first.slug}/completed")
  end

  it "never opens the lawyer's page, even when the lawyer shares the inbox" do
    people.third.update!(email: 'home@example.com')
    finish(people.first)

    get "/s/#{people.first.slug}"
    expect(response).to redirect_to("/s/#{people.second.slug}")

    finish(people.second)

    people.first(2).each do |client|
      get "/s/#{client.slug}"
      expect(response).to redirect_to("/s/#{client.slug}/completed")
    end
  end

  it 'leaves agreements alone that never put two people in one step' do
    submission.update!(template_submitters: submission.template_submitters.map { |item| item.except('order') })
    finish(people.first)

    get "/s/#{people.first.slug}"
    expect(response).to redirect_to("/s/#{people.first.slug}/completed")
  end

  it 'stops when someone declined, or the agreement closed, or there is no email address' do
    finish(people.first)
    next_signer = -> { BennettSharedInbox.next_signer(Submitter.find(people.first.id)) }

    expect(next_signer.call).to eq(people.second)

    [[people.second, { declined_at: Time.current }], [people.third, { declined_at: Time.current }],
     [submission, { expire_at: 1.minute.ago }], [submission, { archived_at: Time.current }]].each do |record, change|
      record.update!(change)
      expect(next_signer.call).to be_nil, change.to_s
      record.update!(change.transform_values { nil })
    end

    people.first(2).each { |person| person.update!(email: nil) }
    expect(next_signer.call).to be_nil
  end

  it 'does not open the page of someone who only gets a copy' do
    second = people.second.uuid
    submission.update!(template_submitters: submission.template_submitters.map do |item|
      item['uuid'] == second ? item.merge('is_viewer' => true) : item
    end)
    finish(people.first)

    expect(BennettSharedInbox.next_signer(Submitter.find(people.first.id))).to be_nil
  end

  describe 'saved signatures' do
    let(:attachment) do
      ActiveStorage::Attachment.create!(
        blob: ActiveStorage::Blob.create_and_upload!(io: Rails.root.join('spec/fixtures/sample-image.png').open,
                                                     filename: 'signature.png'),
        name: 'attachments', record: people.first
      )
    end
    let(:later) { create(:submission, :with_submitters, template:, created_by_user: author).submitters.min_by(&:id) }

    def offered(person)
      signed = { person.email => Submitters::FindRememberedSignature.sign_signature_uuid(attachment.uuid) }

      Submitters::FindRememberedSignature.call(person, { signed_signature_uuids: signed })
    end

    it 'are never offered to another person who signs the same agreement' do
      expect(offered(people.first)).to eq(attachment)
      expect(offered(people.second)).to be_nil

      people.second.update!(name: 'Alex Sample')
      expect(offered(people.second)).to be_nil

      people.first(2).each { |person| person.update!(name: nil) }
      attachment.reload
      expect(offered(people.second)).to be_nil
    end

    it 'are offered later only to the same name at the same address' do
      later.update!(name: ' alex  SAMPLE ', email: 'home@example.com')
      expect(offered(later)).to eq(attachment)

      later.update!(name: 'Sam Sample')
      expect(offered(later)).to be_nil

      later.update!(name: 'Alex Sample', email: 'sam@example.com')
      expect(offered(later)).to be_nil

      later.update!(name: '', email: 'home@example.com')
      people.first.update!(name: '')
      attachment.reload
      expect(offered(later)).to be_nil
    end
  end
end
