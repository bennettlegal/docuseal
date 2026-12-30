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

  it 'waits for both people before the next step, whoever shares the inbox' do
    people.third.update!(email: 'home@example.com')
    finish(people.first)

    get "/s/#{people.first.slug}"
    expect(response).to redirect_to("/s/#{people.second.slug}")
  end

  it 'stops when someone declined or the agreement closed' do
    finish(people.first)
    people.second.update!(declined_at: Time.current)

    get "/s/#{people.first.slug}"
    expect(response).to redirect_to("/s/#{people.first.slug}/completed")

    people.second.update!(declined_at: nil)
    submission.update!(expire_at: 1.minute.ago)

    expect(BennettSharedInbox.next_signer(people.first.reload)).to be_nil
  end

  it "does not offer the first person's saved signature to the second" do
    attachment = ActiveStorage::Attachment.create!(
      blob: ActiveStorage::Blob.create_and_upload!(io: Rails.root.join('spec/fixtures/sample-image.png').open,
                                                   filename: 'signature.png'),
      name: 'attachments', record: people.first
    )
    signed = { 'home@example.com' => Submitters::FindRememberedSignature.sign_signature_uuid(attachment.uuid) }
    offered = ->(person) { Submitters::FindRememberedSignature.call(person, { signed_signature_uuids: signed }) }

    expect(offered.call(people.first)).to eq(attachment)
    expect(offered.call(people.second)).to be_nil
  end
end
