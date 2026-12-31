# frozen_string_literal: true

require 'json'
require 'open3'
require 'rbconfig'
require_relative 'helper'

# Repro tests for multi-signer result generation invariants:
# 1. Waiting on a predecessor whose result generation fails must raise, not return empty.
# 2. Rendering a later signer must require every expected predecessor attachment, never
#    falling back to unsigned schema_documents.
# 3. Equal completed_at timestamps must tie-break deterministically by submitter id.
class PredecessorResultGenerationTest < Minitest::Test
  HARNESS = <<~RUBY
    require 'json'
    require 'stringio'

    class Integer
      def second = self
      def seconds = self
    end

    class Object
      def blank? = respond_to?(:empty?) ? empty? : !self
      def present? = !blank?
      def in?(collection) = collection.include?(self)
    end

    class Array
      def pluck(key) = map { |item| item[key] }
      def index_by(&block) = each_with_object({}) { |item, acc| acc[block.call(item)] = item }
    end

    module ActiveRecord
      RecordNotUnique = Class.new(StandardError)
      module Associations
        class Preloader
          def initialize(records:, associations:) = nil
          def call = nil
        end
      end
    end

    module ApplicationRecord
      def self.uncached = yield
    end

    module Rails
      Logger = Struct.new(:errors) do
        def error(err) = errors << err
      end
      def self.logger = @logger ||= Logger.new([])
    end

    module TextUtils
      RTL_REGEXP = /\\A\\z/
    end

    module HexaPDF
      class Document
        attr_reader :source, :config

        def initialize(io:)
          @source = io.read
          @config = {}
        end

        def pages = []
        def catalog = {}
        def acro_form = nil
      end
    end

    FakeLockEvent = Struct.new(:id, :key, :event_name)
    class LockEvent
      @events = []
      class << self
        attr_accessor :events

        def exists?(key:, event_name:)
          @events.any? { |e| e.key == key && e.event_name.to_s == event_name.to_s }
        end

        def where(key:)
          matched = @events.select { |e| e.key == key }
          Struct.new(:items) do
            def order(_col)
              self.class.new(items.sort_by(&:id))
            end

            def to_a = items
            def last = items.last
          end.new(matched)
        end

        def create!(key:, event_name:)
          event = FakeLockEvent.new(@events.size + 1, key, event_name.to_s)
          @events << event
          event
        end
      end
    end

    FakeDocs = Struct.new(:items) do
      def reload = items
      def reset = items
    end

    FakeSubmitter = Struct.new(:id, :completed_at, :documents, :values) do
      def completed_at? = !completed_at.nil?
    end

    FakeAttachment = Struct.new(:uuid, :metadata, :body) do
      def image? = false
      def download = body
    end

    FakeSchemaDocs = Struct.new(:items) do
      def preload(_assoc) = items
      def map(&block) = items.map(&block)
      def find(&block) = items.find(&block)
      def index_by(&block) = items.each_with_object({}) { |item, acc| acc[block.call(item)] = item }
    end

    FakeSubmission = Struct.new(:submitters, :template_schema, :schema_documents, :fields_uuid_index)

    module Submissions
      module_function

      def filtered_conditions_schema(submission)
        submission.template_schema
      end

      def check_item_conditions(item, values, _fields_index)
        condition = item['conditions']&.first
        return true unless condition

        values[condition['field_uuid']] == condition['value']
      end
    end

    root = ARGV.fetch(0)
    scenario = ARGV.fetch(1)
    require File.join(root, 'lib/submissions/ensure_result_generated')
    require File.join(root, 'lib/submissions/generate_result_attachments')

    Submissions::EnsureResultGenerated.send(:remove_const, :CHECK_EVENT_INTERVAL)
    Submissions::EnsureResultGenerated.const_set(:CHECK_EVENT_INTERVAL, 0)

    case scenario
    when 'failed_predecessor_raises'
      s1 = FakeSubmitter.new(101, Time.utc(2026, 12, 31, 12, 0, 0), FakeDocs.new([]), {})
      key = "result_attachments:\#{s1.id}"
      LockEvent.create!(key:, event_name: :start)

      # Simulate the owning worker recording :fail while another worker polls.
      orig_where = LockEvent.method(:where)
      polls = 0
      LockEvent.define_singleton_method(:where) do |**kwargs|
        polls += 1
        LockEvent.create!(key:, event_name: :fail) if polls == 2
        orig_where.call(**kwargs)
      end

      begin
        res = Submissions::EnsureResultGenerated.call(s1)
        puts JSON.generate(raised: nil, returned: res, events: LockEvent.events.map(&:event_name))
      rescue StandardError => e
        puts JSON.generate(raised: e.class.name, message: e.message, events: LockEvent.events.map(&:event_name))
      end

    when 'nested_failed_predecessor_marks_outer_fail'
      t1 = Time.utc(2026, 12, 31, 12, 0, 0)
      t2 = Time.utc(2026, 12, 31, 12, 1, 0)
      orig_doc = FakeAttachment.new('doc-1', {}, 'UNSIGNED-ORIGINAL')
      s1 = FakeSubmitter.new(111, t1, FakeDocs.new([]), {})
      s2 = FakeSubmitter.new(112, t2, FakeDocs.new([]), {})
      submission = FakeSubmission.new([s1, s2], [{ 'attachment_uuid' => 'doc-1' }], FakeSchemaDocs.new([orig_doc]), {})
      s2.define_singleton_method(:submission) { submission }

      key1 = "result_attachments:\#{s1.id}"
      key2 = "result_attachments:\#{s2.id}"
      LockEvent.create!(key: key1, event_name: :start)
      orig_where = LockEvent.method(:where)
      polls = 0
      LockEvent.define_singleton_method(:where) do |**kwargs|
        if kwargs[:key] == key1
          polls += 1
          LockEvent.create!(key: key1, event_name: :fail) if polls == 2
        end
        orig_where.call(**kwargs)
      end

      Submissions::GenerateResultAttachments.define_singleton_method(:call) do |sub|
        build_pdfs_index(sub.submission, submitter: sub, flatten: false)
      end

      begin
        Submissions::EnsureResultGenerated.call(s2)
        puts JSON.generate(raised: nil)
      rescue StandardError => e
        puts JSON.generate(
          raised: e.class.name,
          s1_events: LockEvent.events.select { |ev| ev.key == key1 }.map(&:event_name),
          s2_events: LockEvent.events.select { |ev| ev.key == key2 }.map(&:event_name)
        )
      end

    when 'missing_predecessor_attachment_raises'
      t1 = Time.utc(2026, 12, 31, 12, 0, 0)
      t2 = Time.utc(2026, 12, 31, 12, 1, 0)
      orig_doc = FakeAttachment.new('doc-1', {}, 'UNSIGNED-ORIGINAL')
      s1 = FakeSubmitter.new(201, t1, FakeDocs.new([]), {})
      s2 = FakeSubmitter.new(202, t2, FakeDocs.new([]), {})
      LockEvent.create!(key: "result_attachments:\#{s1.id}", event_name: :complete)
      submission = FakeSubmission.new(
        [s1, s2],
        [{ 'attachment_uuid' => 'doc-1' }],
        FakeSchemaDocs.new([orig_doc]),
        {}
      )

      begin
        pdfs = Submissions::GenerateResultAttachments.build_pdfs_index(submission, submitter: s2, flatten: false)
        puts JSON.generate(raised: nil, sources: pdfs.transform_values(&:source))
      rescue StandardError => e
        puts JSON.generate(raised: e.class.name, message: e.message)
      end

    when 'conditional_later_doc_still_allowed'
      t1 = Time.utc(2026, 12, 31, 12, 0, 0)
      t2 = Time.utc(2026, 12, 31, 12, 1, 0)
      orig_doc1 = FakeAttachment.new('doc-1', {}, 'UNSIGNED-1')
      orig_doc2 = FakeAttachment.new('doc-2', {}, 'UNSIGNED-2')
      signed_doc1 = FakeAttachment.new('signed-1', { 'original_uuid' => 'doc-1' }, 'SIGNED-BY-S1')
      s1 = FakeSubmitter.new(301, t1, FakeDocs.new([signed_doc1]), {})
      s2 = FakeSubmitter.new(302, t2, FakeDocs.new([]), { 'flag' => 'yes' })
      LockEvent.create!(key: "result_attachments:\#{s1.id}", event_name: :complete)
      submission = FakeSubmission.new(
        [s1, s2],
        [
          { 'attachment_uuid' => 'doc-1' },
          { 'attachment_uuid' => 'doc-2', 'conditions' => [{ 'field_uuid' => 'flag', 'value' => 'yes' }] }
        ],
        FakeSchemaDocs.new([orig_doc1, orig_doc2]),
        {}
      )

      pdfs = Submissions::GenerateResultAttachments.build_pdfs_index(submission, submitter: s2, flatten: false)
      puts JSON.generate(sources: pdfs.transform_values(&:source))

    when 'tie_break_equal_completed_at'
      same_time = Time.utc(2026, 12, 31, 12, 0, 0)
      later_time = Time.utc(2026, 12, 31, 12, 5, 0)
      s1 = FakeSubmitter.new(401, same_time, FakeDocs.new([]), {})
      s2 = FakeSubmitter.new(402, same_time, FakeDocs.new([]), {})
      s3 = FakeSubmitter.new(403, later_time, FakeDocs.new([]), {})
      # Deliberately pass in reverse id order to verify tie-breaking is not order-dependent.
      submission = FakeSubmission.new([s2, s1, s3], [], FakeSchemaDocs.new([]), {})

      puts JSON.generate(
        for_s1: Submissions::GenerateResultAttachments.find_last_submitter(submission, submitter: s1)&.id,
        for_s2: Submissions::GenerateResultAttachments.find_last_submitter(submission, submitter: s2)&.id,
        for_s3: Submissions::GenerateResultAttachments.find_last_submitter(submission, submitter: s3)&.id,
        overall_two: Submissions::GenerateResultAttachments.find_last_submitter(
          FakeSubmission.new([s2, s1], [], FakeSchemaDocs.new([]), {})
        )&.id
      )
    else
      raise "unknown scenario: \#{scenario}"
    end
  RUBY

  def run_scenario(name)
    out, err, status = Open3.capture3(RbConfig.ruby, '-e', HARNESS, BennettTest::ROOT, name)
    assert status.success?, "scenario #{name} failed:\nstdout: #{out}\nstderr: #{err}"
    JSON.parse(out)
  end

  def test_failed_predecessor_raises_instead_of_returning_empty
    result = run_scenario('failed_predecessor_raises')
    assert_equal 'Submissions::EnsureResultGenerated::GenerationFailed', result['raised']
    assert_equal %w[start fail], result['events']
  end

  def test_nested_failed_predecessor_records_outer_fail_without_duplicating_inner_fail
    result = run_scenario('nested_failed_predecessor_marks_outer_fail')
    assert_equal 'Submissions::EnsureResultGenerated::GenerationFailed', result['raised']
    assert_equal %w[start fail], result['s1_events']
    assert_equal %w[start fail], result['s2_events']
  end

  def test_missing_predecessor_attachment_raises_instead_of_falling_back_to_unsigned
    result = run_scenario('missing_predecessor_attachment_raises')
    assert_equal 'Submissions::GenerateResultAttachments::MissingPredecessorAttachments', result['raised']
  end

  def test_conditional_attachment_activated_by_later_signer_keeps_predecessor_signed_docs
    result = run_scenario('conditional_later_doc_still_allowed')
    assert_equal({ 'doc-1' => 'SIGNED-BY-S1', 'doc-2' => 'UNSIGNED-2' }, result['sources'])
  end

  def test_equal_completed_at_tie_breaks_deterministically_by_submitter_id
    result = run_scenario('tie_break_equal_completed_at')
    assert_nil result['for_s1']
    assert_equal 401, result['for_s2']
    assert_equal 402, result['for_s3']
    assert_equal 402, result['overall_two']
  end
end
