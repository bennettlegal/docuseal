# frozen_string_literal: true

# Added by Bennett Legal on 2026-12-30.
#
# Two people can sign one agreement from one email address, such as a couple.
# Each of them still signs their own part, under their own name.
module BennettSharedInbox
  module_function

  # Who signs next from the same inbox. One link in one email is then enough for
  # both people, even when the second one comes back to it later. Only for people
  # who were deliberately put in the same step: a finished client's link never
  # opens the page of the lawyer, or of anyone else who signs at another step.
  def next_signer(submitter)
    submission = submitter.submission

    return if submitter.email.blank? || !submitter.completed_at?
    return if submission.completed_at? || submission.archived_at? || submission.expired?
    return if submission.submitters.any?(&:declined_at?)

    steps = (submission.template_submitters || submission.template.submitters).to_h { |s| s.values_at('uuid', 'order') }
    step = steps[submitter.uuid]

    return if step.nil?

    submission.submitters.sort_by(&:id).find do |other|
      other.id != submitter.id && other.email == submitter.email && steps[other.uuid] == step &&
        !other.completed_at? && !other.viewer? && Submitters.current_submitter_order?(other)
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
