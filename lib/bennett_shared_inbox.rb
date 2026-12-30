# frozen_string_literal: true

# Added by Bennett Legal on 2026-12-30.
#
# Two people can sign one agreement from one email address, such as a couple.
# Each of them still signs their own part, under their own name.
module BennettSharedInbox
  module_function

  # Whose page someone's link opens instead of their own. A finished signer's
  # link opens the other person's, so one link in one email is enough for both,
  # even when the second one comes back to it later.
  def page_instead(submitter)
    submission = submitter.submission

    return if submission.completed_at?

    others = same_step_and_inbox(submitter)
    declined = others.find(&:declined_at?)

    # The agreement is closed for both of them, signed already or not. That page says so.
    return declined if declined
    return unless submitter.completed_at?
    return if submission.archived_at? || submission.expired? || submission.submitters.any?(&:declined_at?)

    others.find { |other| !other.completed_at? && Submitters.current_submitter_order?(other) }
  end

  # The two people's pages look alike, so the page says whose turn it is.
  def turn(submitter)
    return if submitter.viewer?

    others = same_step_and_inbox(submitter).select { |other| other.name.present? }

    return if others.empty? || submitter.name.blank?

    signed, waiting = others.partition(&:completed_at?)

    { name: submitter.name, signed: signed.map(&:name), next: waiting.map(&:name) }
  end

  # Only people JUD deliberately put in one step: a finished client's link never
  # opens the page of the lawyer, or of anyone else who signs at another step.
  # On a public link anyone can type any email address, so an address proves
  # nothing there, and agreements that staff send by hand stay as DocuSeal has them.
  def same_step_and_inbox(submitter)
    submission = submitter.submission

    return [] if submitter.email.blank? || !submission.source_api?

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
