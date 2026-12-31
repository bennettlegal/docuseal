# frozen_string_literal: true

# Added by Bennett Legal on 2026-12-30.
module BennettCoClient
  module_function

  # The decline action holds the submission lock shared with signing. Expire
  # all links before releasing it, even if another person already has a tab open.
  def close_on_decline!(submission, person)
    return unless agreement?(submission) && person.declined_at

    submission.update!(expire_at: person.declined_at)
  end

  def declined_at(submission)
    return unless agreement?(submission)

    submission.submitters.filter_map(&:declined_at).min
  end

  def agreement?(submission)
    return false unless submission.source_api? && submission.variables.is_a?(Hash)

    request = submission.variables['bennett_co_client_request']

    request.is_a?(String) && !request.strip.empty?
  end
end
