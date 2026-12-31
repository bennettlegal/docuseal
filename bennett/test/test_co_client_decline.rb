# frozen_string_literal: true

require_relative 'helper'
require_relative '../../lib/bennett_co_client'

class CoClientDeclineTest < Minitest::Test
  Signer = Struct.new(:declined_at)
  Submission = Struct.new(:source_api?, :variables, :submitters, :expire_at) do
    def update!(expire_at:)
      self.expire_at = expire_at
    end
  end

  def setup
    @time = Time.utc(2026, 12, 30, 20)
    @tag = { 'bennett_co_client_request' => 'synthetic' }
    @signers = [Signer.new, Signer.new, Signer.new]
    @submission = Submission.new(true, @tag, @signers, @time + 3600)
  end

  def test_either_client_or_the_lawyer_closes_all_links_at_decline
    assert_nil BennettCoClient.declined_at(@submission)
    @signers.each do |person|
      @submission.expire_at = @time + 3600
      person.declined_at = @time
      BennettCoClient.close_on_decline!(@submission, person)
      assert_equal @time, @submission.expire_at
      assert_equal @time, BennettCoClient.declined_at(@submission)
      assert_equal [person], @signers.select(&:declined_at)
      person.declined_at = nil
    end
  end

  def test_an_ordinary_retainer_or_non_api_agreement_keeps_its_own_expiry
    person = @signers.first
    person.declined_at = @time
    invalid = ['', '  ', false, 0, []].map { |tag| [true, { 'bennett_co_client_request' => tag }] }
    [[false, @tag], [true, nil], [true, {}], *invalid].each do |api, variables|
      other = Submission.new(api, variables, @signers, @time + 3600)
      BennettCoClient.close_on_decline!(other, person)
      assert_equal @time + 3600, other.expire_at
      assert_nil BennettCoClient.declined_at(other)
    end
  end
end
