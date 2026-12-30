# frozen_string_literal: true

# Added by Bennett Legal on 2026-12-30.
#
# A one-off agreement JUD has already prepared as finished PDF pages, such as
# the page that adds a second client to a case with the first client's signed
# agreement attached. JUD's clone call carries the pages, who signs, and where.
# The pages go through DocuSeal's own upload code, the same as a file staff
# upload in the editor. Nothing is sent from here: JUD reads the template back
# and creates the submission in a separate call.
module BennettPdfTemplate
  FIELD_TYPES = %w[signature initials date checkbox text].freeze
  MAX_DOCUMENTS = 5
  MAX_SUBMITTERS = 5
  MAX_FIELDS = 100
  AREA_SIDES = %i[x y w h].freeze

  Invalid = Class.new(StandardError)

  module_function

  def create!(source, params, author:)
    spec = permitted(params)
    files = build_files(spec[:documents])
    submitters = build_submitters(spec[:submitters])
    template = author.account.templates.new(
      author:, submitters:, name: params[:name].presence || source.name, external_id: params[:external_id].presence,
      source: :api, shared_link: false, preferences: { 'submitters_order' => 'preserved' },
      folder: TemplateFolders.find_or_create_by_name(author, params[:folder_name])
    )

    Templates.maybe_assign_access(template)

    template.save!

    fill!(template, files, spec[:fields])
  end

  # The page images are made on other database connections, so this cannot be
  # one transaction. A template that cannot be finished is removed instead.
  def fill!(template, files, fields)
    documents, = Templates::CreateAttachments.call(template, { files: })

    template.update!(
      schema: documents.map { |doc| { attachment_uuid: doc.uuid, name: FilenameUtils.basename(doc.blob[:filename]) } },
      fields: build_fields(fields, template.submitters, documents)
    )

    template
  rescue StandardError => e
    template.destroy!

    raise e unless e.is_a?(Templates::CreateAttachments::PdfEncrypted) || e.is_a?(Pdfium::PdfiumError)

    raise Invalid, 'A document could not be read'
  end

  def permitted(params)
    params.require(:bennett_pdf).permit(
      documents: %i[name file],
      submitters: %i[name order],
      fields: [:name, :role, :type, :title, :description, :required, :readonly, :default_value,
               { preferences: {}, areas: %i[document page x y w h] }]
    )
  end

  def build_files(documents)
    check(documents, MAX_DOCUMENTS, 'documents').map do |document|
      data = Base64.strict_decode64(document[:file].to_s)

      raise Invalid, 'Every document must be a named PDF' unless document[:name].present? && data.start_with?('%PDF-')

      ActionDispatch::Http::UploadedFile.new(
        tempfile: StringIO.new(data), filename: "#{document[:name].tr('/', '-')}.pdf",
        type: Templates::CreateAttachments::PDF_CONTENT_TYPE
      )
    rescue ArgumentError
      raise Invalid, 'Every document must be a named PDF'
    end
  end

  def build_submitters(submitters)
    items = check(submitters, MAX_SUBMITTERS, 'submitters').map do |submitter|
      { 'name' => submitter[:name].to_s.strip, 'uuid' => SecureRandom.uuid, 'order' => Integer(submitter[:order]) }
    end

    return items if items.pluck('name').all?(&:present?) && items.pluck('name').uniq.size == items.size

    raise Invalid, 'Every submitter needs its own name'
  rescue ArgumentError, TypeError
    raise Invalid, 'Every submitter needs an order'
  end

  def build_fields(fields, submitters, documents)
    uuids = submitters.to_h { |submitter| submitter.values_at('name', 'uuid') }

    check(fields, MAX_FIELDS, 'fields').map do |field|
      raise Invalid, "Unknown field type: #{field[:type]}" unless FIELD_TYPES.include?(field[:type])
      raise Invalid, "Unknown field role: #{field[:role]}" unless uuids[field[:role]]

      {
        'uuid' => SecureRandom.uuid, 'submitter_uuid' => uuids[field[:role]],
        'name' => field[:name].to_s, 'type' => field[:type],
        'required' => field[:required] != false, 'readonly' => field[:readonly] == true,
        'title' => field[:title], 'description' => field[:description], 'default_value' => field[:default_value],
        'preferences' => field[:preferences].to_h, 'areas' => build_areas(field[:areas], documents)
      }.compact
    end
  end

  def build_areas(areas, documents)
    Array.wrap(areas).map do |area|
      index, page = area.values_at(:document, :page).map { |value| Integer(value) }
      x, y, w, h = area.values_at(*AREA_SIDES).map { |value| Float(value) }
      document = documents[index] unless index.negative?

      raise Invalid, 'A field is not on a page' unless
        document && page.between?(0, document.metadata['pdf']['number_of_pages'] - 1) &&
        x >= 0 && y >= 0 && w.positive? && h.positive? && x + w <= 1 && y + h <= 1

      { 'x' => x, 'y' => y, 'w' => w, 'h' => h, 'page' => page, 'attachment_uuid' => document.uuid }
    end
  rescue ArgumentError, TypeError
    raise Invalid, 'A field is not on a page'
  end

  def check(items, limit, label)
    return items if items.is_a?(Array) && items.size.between?(1, limit)

    raise Invalid, "Send between 1 and #{limit} #{label}"
  end
end
