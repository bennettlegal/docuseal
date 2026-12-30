# frozen_string_literal: true

# Added by Bennett Legal on 2026-12-30.
#
# A one-off agreement JUD has already prepared as finished PDF pages, such as
# the page that adds a second client to a case with the first client's signed
# agreement attached. JUD's clone call carries the pages, who signs, and where.
# The pages go through DocuSeal's own upload code, the same as a file staff
# upload in the editor. Nothing is sent from here: JUD reads the template back
# and creates the submission in a separate call.
#
# People sign what this makes, so nothing is guessed or corrected: a call that
# is not exactly right is refused before anything is saved.
module BennettPdfTemplate
  FIELD_TYPES = %w[signature initials date checkbox text].freeze
  MAX_DOCUMENTS = 5
  MAX_SUBMITTERS = 5
  MAX_FIELDS = 100
  MAX_PAGES = 200
  # DocuSeal draws every page at one width, so a very tall page is a very big picture.
  MAX_PAGE_SHAPE = 5
  # What someone has to do themselves: DocuSeal takes a value that is already there as done.
  BY_HAND = %w[signature initials checkbox].freeze

  TEXT = ->(value) { value.is_a?(String) && value.present? && value.exclude?("\0") }
  WHOLE = ->(value) { value.is_a?(Integer) && value.between?(0, 10_000) }
  FRACTION = ->(value) { (value.is_a?(Float) || value.is_a?(Integer)) && value.between?(0, 1) }
  YES_NO = ->(value) { [true, false].include?(value) }

  DOCUMENT = { 'name' => TEXT, 'file' => TEXT }.freeze
  SUBMITTER = { 'name' => TEXT, 'order' => WHOLE }.freeze
  LIST = ->(value) { value.is_a?(Array) }
  OBJECT = ->(value) { value.is_a?(Hash) }

  CALL = { 'documents' => LIST, 'submitters' => LIST, 'fields' => LIST }.freeze
  FIELD = { 'name' => TEXT, 'role' => TEXT, 'type' => FIELD_TYPES.method(:include?), 'areas' => LIST }.freeze
  FIELD_OPTIONS = { 'title' => TEXT, 'description' => TEXT, 'default_value' => TEXT, 'required' => YES_NO,
                    'readonly' => YES_NO, 'preferences' => OBJECT }.freeze
  PREFERENCES = { 'format' => TEXT, 'font_size' => ->(value) { value.is_a?(Integer) && value.between?(6, 24) },
                  'valign' => %w[top center bottom].method(:include?), 'with_signature_id' => YES_NO }.freeze
  AREA = { 'document' => WHOLE, 'page' => WHOLE, 'x' => FRACTION, 'y' => FRACTION, 'w' => FRACTION,
           'h' => FRACTION }.freeze

  Invalid = Class.new(StandardError)

  module_function

  def create!(source, params, author:)
    name, external_id, folder_name = read_labels(params)
    documents, submitters, fields = read(params[:bennett_pdf])

    template = author.account.templates.new(
      author:, name: name || source.name, external_id:, source: :api, shared_link: false,
      preferences: { 'submitters_order' => 'preserved' },
      submitters: submitters.map { |submitter| submitter.merge('uuid' => SecureRandom.uuid) },
      folder: TemplateFolders.find_or_create_by_name(author, folder_name)
    )

    Templates.maybe_assign_access(template)

    template.save!

    fill!(template, documents, fields)
  end

  # The page images are made on other database connections, so this cannot be
  # one transaction. A template that cannot be finished is removed instead.
  def fill!(template, documents, fields)
    files = documents.map do |document|
      ActionDispatch::Http::UploadedFile.new(
        tempfile: StringIO.new(document['data']), filename: "#{document['name'].tr('/', '-')}.pdf",
        type: Templates::CreateAttachments::PDF_CONTENT_TYPE
      )
    end

    attachments, = Templates::CreateAttachments.call(template, { files: })

    template.update!(
      schema: attachments.map do |attachment|
        { attachment_uuid: attachment.uuid, name: FilenameUtils.basename(attachment.blob[:filename]) }
      end,
      fields: build_fields(fields, template.submitters, attachments)
    )

    template
  rescue StandardError
    template.destroy!

    raise
  end

  def build_fields(fields, submitters, attachments)
    uuids = submitters.to_h { |submitter| submitter.values_at('name', 'uuid') }

    fields.map do |field|
      areas = field['areas'].map do |area|
        area.except('document').merge('attachment_uuid' => attachments[area['document']].uuid)
      end

      { 'uuid' => SecureRandom.uuid, 'submitter_uuid' => uuids[field['role']], 'required' => true, 'readonly' => false,
        'preferences' => {}, **field.except('role'), 'areas' => areas }
    end
  end

  def read_labels(params)
    params.values_at(:name, :external_id, :folder_name).map do |label|
      next if label.nil? || label == ''

      refuse('The name, external_id and folder_name must be text') unless TEXT.call(label)

      label
    end
  end

  def read(value)
    value = value.to_unsafe_h if value.is_a?(ActionController::Parameters)
    spec = check(value, CALL, {}, 'bennett_pdf')
    documents = read_documents(spec['documents'])
    submitters = read_submitters(spec['submitters'])

    [documents, submitters, read_fields(spec['fields'], submitters, documents.pluck('pages'))]
  end

  def read_documents(documents)
    check_list(documents, MAX_DOCUMENTS, DOCUMENT, {}, 'document').map do |document|
      data = Base64.strict_decode64(document['file'])

      refuse('Every document must be a PDF') unless data.start_with?('%PDF-')

      { 'name' => document['name'], 'data' => data, 'pages' => count_pages(data) }
    rescue ArgumentError
      refuse('Every document must be a base64 PDF')
    end
  end

  # DocuSeal would save an encrypted file as a new, different one.
  def count_pages(data)
    pdf = Pdfium::Document.open_bytes(data)

    refuse('A document is encrypted') if pdf.encrypted?
    refuse("Every document must have 1 to #{MAX_PAGES} pages") unless pdf.page_count.between?(1, MAX_PAGES)
    refuse('A page could not be read') unless pdf.page_count.times.all? { |index| page_shape_ok?(pdf, index) }

    pdf.page_count
  rescue Pdfium::PdfiumError
    refuse('A document could not be read')
  ensure
    pdf&.close
  end

  def page_shape_ok?(pdf, index)
    short, long = pdf.page_size(index)&.sort

    pdf.get_page(index).close if short

    short.to_f.positive? && long <= short * MAX_PAGE_SHAPE
  end

  def read_submitters(submitters)
    items = check_list(submitters, MAX_SUBMITTERS, SUBMITTER, {}, 'submitter')

    refuse('Every submitter needs its own name') if items.uniq { |item| item['name'].squish.downcase }.size < items.size

    items
  end

  def read_fields(fields, submitters, pages)
    items = check_list(fields, MAX_FIELDS, FIELD, FIELD_OPTIONS, 'field')
    signing = items.select { |field| field['type'] == 'signature' && field['required'] != false && !field['readonly'] }

    refuse('A field is for someone who is not a submitter') if (items.pluck('role') - submitters.pluck('name')).any?
    refuse('Every submitter needs a required signature') if (submitters.pluck('name') - signing.pluck('role')).any?

    items.each do |field|
      check(field['preferences'], {}, PREFERENCES, 'preferences') if field.key?('preferences')

      if BY_HAND.include?(field['type']) && (field.key?('default_value') || field['readonly'])
        refuse("#{field['name']} has to be filled in by the person")
      end

      # A consent box is shown on the signing page only. Anything else has to be somewhere on the paper.
      refuse("#{field['name']} is not on a page") if field['areas'].empty? && field['type'] != 'checkbox'

      field['areas'].each { |area| check_area(area, pages) }
    end
  end

  def check_area(area, pages)
    x, y, w, h = check(area, AREA, {}, 'area').values_at('x', 'y', 'w', 'h')

    return if area['page'] < pages.fetch(area['document'], 0) && w.positive? && h.positive? && x + w <= 1 && y + h <= 1

    refuse('A field is not on a page')
  end

  def check_list(items, limit, required, optional, label)
    refuse("Send between 1 and #{limit} #{label}s") unless items.size.between?(1, limit)

    items.each { |item| check(item, required, optional, label) }
  end

  def check(item, required, optional, label)
    refuse("Every #{label} must be an object") unless item.is_a?(Hash)

    wrong = (required.keys - item.keys) + item.reject { |key, value| { **required, **optional }[key]&.call(value) }.keys

    refuse("Missing, unknown or wrong in #{label}: #{wrong.uniq.join(', ').truncate(200)}") if wrong.any?

    item
  end

  def refuse(message)
    raise Invalid, message
  end
end
