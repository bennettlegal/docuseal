# frozen_string_literal: true

# Added by Bennett Legal on 2026-12-30.
#
# Two people can sign one agreement from one email address, such as a couple.
# Each of them still signs their own part, under their own name.
module BennettSharedInbox
  module_function

  # Whose page a finished signer's link opens. One link in one email is then
  # enough for both people, even when the second one comes back to it later.
  def next_signer(submitter)
    submission = submitter.submission

    return if !submitter.completed_at? || submission.completed_at?

    others = same_step_and_inbox(submitter)
    declined = others.find(&:declined_at?)

    # The agreement is closed for both of them. That page says so; "signed" would be wrong.
    return declined if declined
    return if submission.archived_at? || submission.expired? || submission.submitters.any?(&:declined_at?)

    others.find { |other| !other.completed_at? && Submitters.current_submitter_order?(other) }
  end

  # The two people's pages look alike, so the page says whose turn it is.
  def turn(submitter)
    others = same_step_and_inbox(submitter).select { |other| other.name.present? }

    return if others.empty? || submitter.name.blank?

    signed, waiting = others.partition(&:completed_at?)

    { name: submitter.name, signed: signed.map(&:name), next: waiting.map(&:name) }
  end

  # Only people who were deliberately put in one step: a finished client's link
  # never opens the page of the lawyer, or of anyone else who signs at another step.
  def same_step_and_inbox(submitter)
    return [] if submitter.email.blank?

    submission = submitter.submission
    steps = (submission.template_submitters || submission.template.submitters).to_h { |s| s.values_at('uuid', 'order') }
    step = steps[submitter.uuid]

    return [] if step.nil?

    submission.submitters.sort_by(&:id).select do |other|
      other.id != submitter.id && other.email == submitter.email && steps[other.uuid] == step && !other.viewer?
    end
  end

  # A saved signature belongs to a person, not to everyone who shares an inbox.
  # Two signers of one agreement are two people, even when both have one name.
  def same_person?(one, other)
    return one.id == other.id if one.submission_id == other.submission_id

    one.email.present? && one.email == other.email &&
      one.name.present? && normalize(one.name) == normalize(other.name)
  end

  def normalize(name)
    name.to_s.squish.downcase
  end
end
