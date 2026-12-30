# frozen_string_literal: true

# Added by Bennett Legal on 2026-12-30.
#
# Two people can sign one agreement from one email address, such as a couple.
# Each of them still signs their own part, under their own name.
module BennettSharedInbox
  module_function

  # Who signs next from the same inbox. One link in one email is then enough for
  # both people, even when the second one comes back to it later.
  def next_signer(submitter)
    submission = submitter.submission

    return if submitter.email.blank? || !submitter.completed_at?
    return if submission.completed_at? || submission.archived_at? || submission.expired?
    return if submission.submitters.any?(&:declined_at?)

    submission.submitters.sort_by(&:id).find do |other|
      other.id != submitter.id && other.email == submitter.email && !other.completed_at? && !other.viewer? &&
        Submitters.current_submitter_order?(other)
    end
  end

  # A saved signature belongs to a person, not to everyone who shares an inbox.
  def same_person?(one, other)
    one.email == other.email && normalize(one.name) == normalize(other.name)
  end

  def normalize(name)
    name.to_s.squish.downcase
  end
end
